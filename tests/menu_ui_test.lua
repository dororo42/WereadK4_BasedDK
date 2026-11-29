-- menu.lua 的主机回环测：设置屏、快捷菜单下载分支、打开书本时的云端对位。
--
-- 为什么值得写：menu.lua 是无模块脚本，所有新逻辑都长在按键循环里，而设备 SMOKE
-- 只渲染一帧、**不进循环**——上一批三个真机缺陷（快捷菜单死键、下载汇总失真、
-- 书架 PAGE 未定义）全在这个盲区里。本套件把 wr.* 换成 mock、把外部模块换成桩，
-- 于是整个脚本能跑起来；_G 装 __index 拦截，"改名后遗留全局"当场报错。
--
-- 分工：Download.book 的取消/汇总语义在 download_batch_test.lua，percent 取舍在
-- sync_test.lua，fraction→页码在 reader_layout_test.lua。这里只钉 menu 自己的事：
-- 它拿哪条参数调谁、屏上出现哪句话、设置有没有落到 config.json。
--
-- 契约：suite 返回失败计数（勿 os.exit）。

package.path = "src/lua/lib/?.lua;src/lua/?.lua;" .. package.path

local fails = 0
local function check(cond, msg)
    if not cond then
        print("FAIL menu_ui: " .. msg)
        fails = fails + 1
    end
end

------------------------------------------------------------------ 共享状态（必须先声明：
-- 下面的 mock/桩闭包引用它们，声明在后会变成全局引用，严格 _G 会当场拦下）
local queue = {}                  -- 阻塞按键脚本（队列空 → "Back"，循环必然收敛）
local poll0_key, poll0_used       -- input_poll(0) 专用通道：非阻塞轮询
local frames, cur_frame
local fb_draws = {}               -- fb_text/ft 坐标流水（左下角加载提示用例断言）
local clock_ms = 5000
local calls = {}                  -- 各桩被怎么调的流水账
local font_fail = {}              -- path → true 表示 freetype 打不开
local dl_result                   -- 下一批 Download.book 的返回值覆盖 {chapters, err, stats}
local reader_ret                  -- 下一次 Reader.open 的返回值覆盖
local reader_ret_seq              -- Reader.open 依序取用的返回队列（跨章连击用）
local reader_on_tick              -- reader.open 第 5 参捕获的 on_tick 闭包（rt tick 用例直调）
local reader_opts                 -- reader.open 第 5 参整表（全书页码用例断言）
local dl_sess                     -- 注入 Download.new_session 的返回值（psvts=nil=纯缓存会话）
local ensure_psvts_ret            -- ensure_session_psvts 桩的补抽结果（nil=抽不到）
local sync_remote_ret, sync_remote_err
local sync_target_ret, sync_target_err
local sync_side, sync_why
local last_book_id, last_rec
local dl_books, dl_chs              -- 已下载 browse 的桩数据（须先于 download 桩声明）
local dl_delete_ok                  -- delete_book 桩的返回值（false=删失败，须报失败回执）
local font_width_nil                -- font_width 桩返回 nil（提示测宽失败的降级路径）
local dl_manifest                   -- load_manifest 桩的返回值（书名根因用例翻它）
local shelf_books                   -- get_shelf 桩返回的书列表（书名 shelf 回退用例翻它）

local function keys_of(t)
    local n = {}
    for k in pairs(t) do n[#n + 1] = tostring(k) end
    table.sort(n)
    return table.concat(n, ", ")
end
-- 严格桩：读到桩里没有的名字就报错，而不是静默 nil。静默 nil 会把"桩没跟 menu.lua
-- 同步"伪装成"菜单坏了"——缺字段在真机是死键，改名在真机是崩溃，两种真缺陷都会漏。
local function strict(t, what)
    return setmetatable(t, {
        __index = function(_, k)
            error(what .. " 桩里没有 ." .. tostring(k) .. "（可用: " .. keys_of(t) .. "）", 0)
        end,
    })
end

------------------------------------------------------------------ wr mock
wr = strict({
    fb_open = function() return true end,
    fb_close = function() end,
    fb_w = function() return 600 end,
    fb_h = function() return 800 end,
    fb_fill = function() end,
    fb_text = function(x, y, s)
        cur_frame[#cur_frame + 1] = tostring(s)
        fb_draws[#fb_draws + 1] = { x = x, y = y, s = tostring(s) }
    end,
    fb_text_ft = function(_ft, x, y, s)
        cur_frame[#cur_frame + 1] = tostring(s)
        fb_draws[#fb_draws + 1] = { x = x, y = y, s = tostring(s) }
    end,
    fb_get = function() return 255 end,
    fb_quant = function() frames[#frames + 1] = cur_frame; cur_frame = {} end,
    fb_refresh = function() end,
    font_load = function(path, px)
        calls[#calls + 1] = { f = "font_load", path = path, px = px }
        if font_fail[path] then return nil end
        return 1
    end,
    font_close = function() end,
    font_width = function(_, s)
        if font_width_nil then return nil, "width-fail" end
        return #tostring(s) * 12
    end,
    input_open = function() return true end,
    input_close = function() end,
    input_poll = function(timeout)
        if timeout == 0 then
            poll0_used = true
            return poll0_key
        end
        return table.remove(queue, 1) or "Back"
    end,
    -- 每次 +1ms：忙等（1500ms 提示停留）花 1500 次迭代收敛，测试里既不死锁也不改变
    -- 任何 3 秒量级的判断（下载限流步长是 1000ms，+1 是噪声级）。
    millis = function() clock_ms = clock_ms + 1; return clock_ms end,
    http_req = function() return nil, "not-in-test" end,
}, "wr")

local function capture()
    frames[#frames + 1] = cur_frame
    cur_frame = {}
end
local function all_text()
    local t = {}
    for _, f in ipairs(frames) do t[#t + 1] = table.concat(f, "|") end
    return table.concat(t, "||")
end
-- 最后一帧（状态翻转后的重绘主菜单）：缺席断言只能看它——all_text 会连开机时的
-- 旧帧一起算进去，登录态翻转前画过的名字永远在。
local function last_frame_text()
    return table.concat(frames[#frames] or {}, "|")
end
local function keys_of(t)
    local n = {}
    for k in pairs(t) do n[#n + 1] = tostring(k) end
    table.sort(n)
    return table.concat(n, ", ")
end
-- 严格桩：读到桩里没有的名字就报错，而不是静默 nil。静默 nil 会把"桩没跟 menu.lua
-- 同步"伪装成"菜单坏了"——缺字段在真机是死键，改名在真机是崩溃，两种真缺陷都会漏。
local function strict(t, what)
    return setmetatable(t, {
        __index = function(_, k)
            error(what .. " 桩里没有 ." .. tostring(k) .. "（可用: " .. keys_of(t) .. "）", 0)
        end,
    })
end

local function keys(...)
    queue = { ... }
end
local function call_of(name)
    for i = #calls, 1, -1 do
        if calls[i].f == name then return calls[i] end
    end
    return nil
end
local function count_of(name)
    local n = 0
    for _, c in ipairs(calls) do if c.f == name then n = n + 1 end end
    return n
end
-- 某次写盘之后发生了哪些 font_load（"设置立即生效"唯一的可观测量）
local function loads_after_write(key)
    local seen, n, sizes = false, 0, {}
    for _, c in ipairs(calls) do
        if c.f == "config_set" and c.key == key then
            seen = true
        elseif seen and c.f == "font_load" then
            n = n + 1
            sizes[#sizes + 1] = tostring(c.px)
        end
    end
    return n, table.concat(sizes, ",")
end
local function frames_matching(pattern)
    local n = 0
    for _, f in ipairs(frames) do
        for _, s in ipairs(f) do
            if s:find(pattern) then n = n + 1 end
        end
    end
    return n
end

------------------------------------------------------------------ 模块桩
local CFG = "/tmp/wr_menu_test_config.json"
local saved_loaded = {}
local function stub(name, tbl)
    saved_loaded[name] = package.loaded[name]
    package.loaded[name] = strict(tbl, name)
end

local CAT = {}
for i = 1, 8 do
    CAT[i] = { chapterUid = "u" .. i, chapterIdx = 9 + i, title = "第" .. i .. "章", wordCount = 200 }
end

os.remove(CFG)
local Config = require("config")
Config.PATH = CFG
local config_set_saved = Config.set
Config.set = function(key, v)                      -- 记录写盘时刻：字体换面必须发生在它之后
    calls[#calls + 1] = { f = "config_set", key = key }
    return config_set_saved(key, v)
end
frames, cur_frame = {}, {}
-- fonts 用真模块（这正是"只留一处字体决策"要验的东西），但取一份干净实例再改 probe：
-- 直接改共享表会把假 probe 漏给后面的测试。
package.loaded.fonts = nil
local Fonts = require("fonts")
Fonts.probe = function() return false end       -- 主机没有设备字体：清单只剩默认项
local DEFAULT_FONT = Fonts.DEFAULT

local api_logged_in = true          -- 必须先于引用它的桩声明（否则闭包捕获全局 nil）
stub("api", {
    has_login = function() return api_logged_in end,
    load_auth = function() return { account = { name = "测试号" }, cookies = {} } end,
    BASE_URL = "https://weread.qq.com",
    get_shelf = function() return { books = shelf_books } end,
})
local auth_status_ret = "已登录"
local auth_login_ret, auth_logout_ret
stub("auth", {
    status = function() return auth_status_ret end,
    clear_screen = function(m)
        cur_frame[#cur_frame + 1] = "CLR:" .. tostring(m)
        capture()
    end,
    renew = function() return "cooling" end,
    draw_login_screen = function()
        calls[#calls + 1] = { f = "draw_login_screen" }
    end,
    login = function(draw_cb)
        calls[#calls + 1] = { f = "auth_login" }
        local r = auth_login_ret
        auth_login_ret = nil
        if r then
            api_logged_in = true               -- 登录成功 → 登录态翻转（设置项同位换标签）
            -- 真实现里出码回调由 Auth.login 在拿到 URL 时调；桩必须同样调它，
            -- 否则「屏上出码」永远测不到。
            if draw_cb then draw_cb("https://weread.qq.com/qr-in-test") end
            return r
        end
        return nil, "not-in-test"
    end,
    logout = function()
        calls[#calls + 1] = { f = "auth_logout" }
        local r = auth_logout_ret
        auth_logout_ret = nil
        if r ~= nil then return r end
        api_logged_in = false                  -- 退出成功 → 登录态翻转
        return true
    end,
})
stub("shelf", { run = function() calls[#calls + 1] = { f = "shelf" }; return "B77" end })
stub("log", {
    errors = 0,
    info = function() end,
    error = function() end,
    debug = function() end,
    tail = function() return {} end,
    error_count = function() return 0 end,
})
stub("progress", {
    get_last = function() return last_book_id end,
    get = function() return last_rec end,
    set = function(_b, idx, page, _title, total_pages)
        calls[#calls + 1] = { f = "progress_set", idx = idx, page = page, total = total_pages }
        return true
    end,
})
stub("report", {
    send_reading = function(o, secs)
        calls[#calls + 1] = { f = "send_reading", secs = secs, psvts = o.psvts }
        return math.ceil((secs or 0) / 30)
    end,
    send = function(o)
        calls[#calls + 1] = { f = "report_send", idx = o.chapter_idx, page = o.page,
            psvts = o.psvts }
        return { accepted = true, percent = 63 }
    end,
    -- 桩只回一个"看得懂"的百分比；断言打在 menu 传进来的参数上（不在此复制公式）。
    position_of = function(_chs, idx, page, total)
        calls[#calls + 1] = { f = "position_of", idx = idx, page = page, total = total }
        local pct = (page and total) and math.floor((page - 1) / total * 100 + 0.5) or nil
        return pct and { percent = pct } or nil, "no_position"
    end,
})
stub("download", {
    fetch_catalog = function(b)
        calls[#calls + 1] = { f = "fetch_catalog", book = b }
        return CAT
    end,
    find_chapter = function(chs, idx)
        for _, c in ipairs(chs) do if c.chapterIdx == idx then return c end end
    end,
    chapter_pos = function(chs, idx)
        for i, c in ipairs(chs) do if c.chapterIdx == idx then return i end end
    end,
    ensure_chapter = function() return "正文正文正文" end,
    book_page_pos = function(_b, _chs, idx)
        calls[#calls + 1] = { f = "book_page_pos", idx = idx }
        return { before = 40, total = 300 }
    end,
    record_chapter_pages = function(_b, idx, n)
        calls[#calls + 1] = { f = "record_pages", idx = idx, n = n }
        return true
    end,
    new_session = function()
        -- dl_sess 可注入「纯缓存会话」形态（psvts=nil）；默认维持有 psvts 的旧形态
        if dl_sess then return dl_sess end
        return { psvts = "ps", pclts = "pc", token = "tk" }
    end,
    -- rt 懒抽（menu 上报前补抽 psvts）：桩记录调用次数并按注入值填回会话
    ensure_session_psvts = function(_b, s)
        calls[#calls + 1] = { f = "ensure_psvts" }
        s.tried = true
        if ensure_psvts_ret then
            s.psvts, s.pclts, s.token = ensure_psvts_ret, "pc2", "tk2"
            return s.psvts, nil
        end
        return nil, "no-psvts"
    end,
    is_spooled = function() return false end,
    save_manifest = function(id, title, chs2, author, title_ok)
        calls[#calls + 1] = { f = "save_manifest", id = id, title = title,
            n = chs2 and #chs2 or 0, author = author, title_ok = title_ok }
        return true
    end,
    -- 书名/章节名分界（resolve_book_title 用）：真比较——manifest 题名撞目录章名即嫌疑
    title_in_catalog = function(t, chs)
        t = tostring(t or "")
        if t == "" then return false end
        for _, c in ipairs(chs or {}) do
            if tostring(c.title or "") == t then return true end
        end
        return false
    end,
    load_manifest = function(_id) return dl_manifest end,
    list_books = function()
        calls[#calls + 1] = { f = "dl_list_books" }
        return dl_books
    end,
    list_downloaded_chapters = function(_id)
        calls[#calls + 1] = { f = "dl_list_chs" }
        return dl_chs
    end,
    delete_book = function(id)
        calls[#calls + 1] = { f = "dl_delete_book", id = id }
        return dl_delete_ok, "not downloaded"
    end,
    delete_all = function()
        calls[#calls + 1] = { f = "dl_delete_all" }
        return true
    end,
    asset_dir = function(_b, _uid) return "/tmp/stub_assets" end,
    book = function(_b, count, from, cb)
        calls[#calls + 1] = { f = "dl_book", count = count, from = from }
        if dl_result then
            local r = dl_result
            dl_result = nil
            return r[1], r[2], r[3]
        end
        local stats = { total = 3, done = 0, ok = 0, fail = 0, cancelled = false }
        for i = 1, 3 do
            stats.done, stats.ok = i, i
            if cb(i, 3, "第" .. i .. "章") == false then
                stats.cancelled = true
                break
            end
            clock_ms = clock_ms + 1000          -- 每章之间过 1 秒：喂给 menu 的 3s 限流
        end
        return CAT, nil, stats
    end,
})
stub("sync", {
    SAME_THRESHOLD_PERCENT = 2,
    remote = function(b)
        calls[#calls + 1] = { f = "sync_remote", book = b }
        return sync_remote_ret, sync_remote_err
    end,
    target = function()
        calls[#calls + 1] = { f = "sync_target" }
        return sync_target_ret, sync_target_err
    end,
    choose = function(_r, _t, local_pct, local_pos)
        calls[#calls + 1] = { f = "sync_choose", local_pct = local_pct, local_pos = local_pos }
        return sync_side, sync_why
    end,
})
stub("reader", {
    _hint_width = function(font_width, text, fallback_px)
        local w = font_width and font_width(text)
        if type(w) == "number" and w >= 0 then return w end
        return #tostring(text or "") * (fallback_px or 10)
    end,
    open = function(_body, title, start, _dir, opts)
        calls[#calls + 1] = { f = "reader_open", start = start, title = title }
        reader_on_tick = opts and opts.on_tick or nil
        reader_opts = opts
        local r
        if reader_ret_seq then
            r = table.remove(reader_ret_seq, 1)   -- 队列耗尽 → nil → 默认 exit
        else
            r = reader_ret
            reader_ret = nil
        end
        return r or { page = 2, total_pages = 9, action = "exit" }
    end,
})

-- downloaded 用真实模块（离线跨章续读/删除入口是本轮修复对象），依赖全走上面的桩；
-- epub 只在导出分支被调，本套件不驱动——放个会报错的桩。安装必须晚于全部依赖桩
-- （downloaded 在加载期捕获模块引用）。
stub("epub", { export = function() error("epub.export 不该在本套件被调", 0) end })
package.loaded.downloaded = nil
local RealDownloaded = require("downloaded")
stub("downloaded", RealDownloaded)

------------------------------------------------------------------ 严格全局
setmetatable(_G, {
    __index = function(_, k)
        error("undefined global read: " .. tostring(k), 0)
    end,
})

------------------------------------------------------------------ 跑菜单
local function run_menu()
    frames, cur_frame = {}, {}
    clock_ms = 5000
    poll0_used = false            -- poll0_key 由各用例在 reset_state 之后设置，别在这里清
    SMOKE = false
    local ok, err = pcall(loadfile("src/lua/menu.lua"))
    return ok, err
end

-- 复位每个用例的桩状态
local function reset_state()
    calls, fb_draws = {}, {}
    sync_remote_ret, sync_remote_err = nil, "request failed: not-in-test"
    sync_target_ret, sync_target_err = nil, nil
    sync_side, sync_why = "local", "same"
    reader_ret, dl_result = nil, nil
    reader_ret_seq = nil
    reader_on_tick, dl_sess, reader_opts = nil, nil, nil
    ensure_psvts_ret = "ps2"
    poll0_key = nil
    auth_status_ret = "已登录"
    api_logged_in = true
    auth_login_ret, auth_logout_ret = nil, nil
    last_book_id, last_rec = nil, nil
    dl_books, dl_chs = {}, {}
    dl_delete_ok, font_width_nil = true, false
    dl_manifest = { title = "B77真书名", author = "B77作者" }
    shelf_books = {}
end
local function reading_state()
    last_book_id = "B77"
    last_rec = { chapter_idx = 10, page = 3, total_pages = 9 }
end

------------------------------------------------------------------ 用例
-- 1) 主菜单五项齐全（含曾被做成死项的「同步进度」）+ 账号名
reset_state()
keys("Back")
local ok, err = run_menu()
check(ok, "主菜单应跑通，实得 " .. tostring(err))
local txt = all_text()
for _, name in ipairs({ "继续阅读", "书架", "已下载", "设置", "退出" }) do
    check(txt:find(name, 1, true) ~= nil, "首屏应列出「" .. name .. "」，实得 " .. txt:sub(1, 120))
end
check(txt:find("测试号", 1, true) ~= nil, "首屏应显示账号名")
check(txt:find("已登录", 1, true) ~= nil, "页脚应显示账号状态（Auth.status）")
check(txt:match("%d%d%-%d%d %d%d:%d%d") ~= nil, "标题行右侧应有 MM-DD HH:MM 时钟")

-- 1a2) 登录失效态：菜单追加「扫码登录」（只在用户显式选择时才出码）
reset_state()
auth_status_ret = "离线·登录失效"
keys("Back")
ok, err = run_menu()
check(ok, "离线失效态应跑通，实得 " .. tostring(err))
txt = all_text()
check(txt:find("扫码登录", 1, true) ~= nil, "登录失效时必须提供扫码登录入口")
check(txt:find("离线·登录失效", 1, true) ~= nil, "页脚应如实显示离线·登录失效")
check(txt:find("已登录", 1, true) == nil, "失效态不得再显示「已登录」")

-- 1b) 检查连接入口：调 Auth.renew(true) 并如实回报结论
reset_state()
keys("Down", "Down", "Down", "Press",          -- 主菜单 → 设置
     "Down", "Down", "Down", "Down", "Down", "Down", "Down", "Press")  -- 检查连接（可选项第 8 = Down×7）
ok, err = run_menu()
check(ok, "检查连接应跑通，实得 " .. tostring(err))
check(all_text():find("正在检测连接", 1, true) ~= nil, "检测中应有过程提示")
check(all_text():find("检查连接: 状态未变（冷却中）", 1, true) ~= nil,
    "renew 结论应如实回报，实得 " .. all_text():sub(1, 200))

-- 2) 设置 → 字体：face 打不开时不得写配置（坏路径会让下次翻页无声降级）
reset_state()
keys("Down", "Down", "Down", "Press",         -- 主菜单 → 设置（第 4 项）
     "Down", "Down", "Down", "Down", "Press", -- 设置 → 字体（第 5 项）
     "Press")                                -- 值选择 → 唯一候选
font_fail[DEFAULT_FONT] = true
ok, err = run_menu()
font_fail[DEFAULT_FONT] = nil
check(ok, "字体设置路径应跑通，实得 " .. tostring(err))
check(all_text():find("字体打不开", 1, true) ~= nil,
    "打不开必须说清，实得 " .. all_text():sub(1, 200))
check(Config.load().font_path == nil, "打不开时不该把坏路径写进 config.json")
check(call_of("font_load") ~= nil, "选择时必须先在设备上开一次 face 验证")

-- 3) 设置 → 字体：能打开则落盘，且菜单自身立即换面（这一屏就是预览）
reset_state()
keys("Down", "Down", "Down", "Press", "Down", "Down", "Down", "Down", "Press", "Press")
ok, err = run_menu()
check(ok, "字体切换应跑通，实得 " .. tostring(err))
check(Config.load().font_path == DEFAULT_FONT,
    "打开成功必须落盘，实得 " .. tostring(Config.load().font_path))
check(all_text():find("已切换字体", 1, true) ~= nil, "切换成功要有回执")
local loads = count_of("font_load")
check(loads >= 5,
    "启动 2 面 + 验证 1 次 + 换面后主/小字重开 2 次 = 至少 5 次 font_load（菜单立即生效），实得 " .. loads)
local after, sizes = loads_after_write("font_path")
check(after >= 2 and sizes:find("24", 1, true) and sizes:find("16", 1, true),
    "写盘后必须重开主字(24)与小字(16)，否则这一屏不换面=死键，实得 " .. after .. " 次 [" .. sizes .. "]")

-- 4) 设置 → 云端进度=关：阅读时一个云端请求都不发（说不同步就别联网）
reset_state()
reading_state()
keys("Down", "Down", "Down", "Press",         -- 设置（第 4 项）
     "Down", "Down", "Down", "Down", "Down", "Press", -- 云端进度（第 7 项）→ 值选择
     "Down", "Press",                        -- 关
     "Back", "Back",                          -- 提示屏 + 退出设置
     "Press")                                 -- 继续阅读（第 1 项）
ok, err = run_menu()
check(ok, "关闭云端进度应跑通，实得 " .. tostring(err))
check(Config.load().progress_sync == false, "设置项必须存布尔 false，实得 "
    .. tostring(Config.load().progress_sync))
check(count_of("sync_remote") == 0,
    "云端进度=关 时不该调 Sync.remote，实得 " .. count_of("sync_remote") .. " 次")
check(count_of("reader_open") >= 1, "仍应正常进入阅读（同步只是附加步）")

-- 5) 继续阅读（同步开）：拉到云端位置 → Reader.open 收到 {fraction=}
Config.set("progress_sync", true)
reset_state()
reading_state()
sync_remote_ret = { chapter_uid = "u3", percent = 80 }
sync_target_ret = { chapter_idx = 12, pos = 3, fraction = 0.4, title = "第3章" }
sync_side, sync_why = "remote", "remote_ahead"
keys("Press")
ok, err = run_menu()
check(ok, "云端对位路径应跑通，实得 " .. tostring(err))
check(count_of("sync_remote") == 1, "打开书时应拉一次云端进度")
local po = call_of("position_of")
check(po and po.idx == 10 and po.page == 3 and po.total == 9,
    "本地百分比必须由记录的 chapter/page/total_pages 换算，实得 "
    .. string.format("%s/%s/%s", tostring(po and po.idx), tostring(po and po.page),
        tostring(po and po.total)))
check(call_of("sync_choose").local_pct == 22,
    "换算结果应交给判异（(3-1)/9≈22%），实得 " .. tostring(call_of("sync_choose").local_pct))
local ro = call_of("reader_open")
check(ro and type(ro.start) == "table" and ro.start.fraction == 0.4,
    "采用云端位置时起始位必须是 {fraction=0.4}，实得 "
    .. (ro and type(ro.start) or "nil"))
check(all_text():find("已同步到云端位置", 1, true) ~= nil,
    "跳转要有回执（静默跳页会让用户以为书坏了）")
local ps = call_of("progress_set")
check(ps and ps.total == 9, "本地进度必须带上 total_pages（下次判异的分母），实得 "
    .. tostring(ps and ps.total))
-- 全书页码口径：打开时把书级 before/total 传给 reader，离章把本章真实页数落盘
check(reader_opts and reader_opts.book_before == 40 and reader_opts.book_total == 300,
    "reader 必须收到全书页码口径（before/total），实得 "
    .. tostring(reader_opts and (tostring(reader_opts.book_before) .. "/"
        .. tostring(reader_opts.book_total))))
local rp = call_of("record_pages")
check(rp and rp.idx == 12 and rp.n == 9,
    "离章必须记录本章真实页数（pages.json 缓存；云端跳章后 cur=12），实得 "
    .. tostring(rp and (tostring(rp.idx) .. "/" .. tostring(rp.n))))
-- 章间加载提示：左下角小字「加载章节 标题」（旧版全屏清屏=闪屏卡顿，用户实证）
txt = all_text()
-- CAT 的 chapterIdx=12 ↔ 标题「第3章」
check(txt:find("加载章节 第3章", 1, true) ~= nil,
    "章间必须出现左下角加载提示（加载章节 第3章），实得 " .. txt:sub(1, 200))
check(txt:find("准备章节", 1, true) == nil, "旧版全屏清屏文案必须绝迹")
local hint_draw
for _, d in ipairs(fb_draws) do
    if d.s:find("加载章节", 1, true) then hint_draw = d end
end
check(hint_draw ~= nil and hint_draw.y >= 700,
    "加载提示必须画在左下角（y≥700），实得 "
    .. tostring(hint_draw and (hint_draw.x .. "/" .. hint_draw.y)))

-- 6) 云端落后本地：留在本地页码，不许谎称已同步
Config.set("progress_sync", true)
reset_state()
reading_state()
sync_remote_ret = { chapter_uid = "u1", percent = 5 }
sync_target_ret = { chapter_idx = 10, pos = 1, fraction = 0.1, title = "第1章" }
sync_side, sync_why = "local", "local_ahead"
keys("Press")
ok, err = run_menu()
check(ok, "本地更靠前应跑通，实得 " .. tostring(err))
local ro2 = call_of("reader_open")
check(ro2 and ro2.start == 3,
    "不采用云端时必须用本地页码，实得 " .. tostring(ro2 and ro2.start))
check(all_text():find("已同步到云端位置", 1, true) == nil, "没跳转就不许说跳了")

-- 7) 「同步进度」入口 = 无视设置、强制拉一次并回报结果
Config.set("progress_sync", false)
reset_state()
reading_state()
sync_remote_ret = { chapter_uid = "u1", percent = 5 }
sync_target_ret = { chapter_idx = 10, pos = 1, fraction = 0.1, title = "第1章" }
sync_side, sync_why = "local", "same"
keys("Down", "Down", "Down", "Press",       -- 主菜单 → 设置（第 4 项）
     "Down", "Down", "Down", "Down", "Down", "Down", "Down", "Down", "Press",  -- 同步进度（可选项第 9 = Down×8）
     "Back")                                 -- 返回设置 → 主菜单 Back 退出
ok, err = run_menu()
check(ok, "同步进度入口应跑通，实得 " .. tostring(err))
check(count_of("sync_remote") == 1,
    "手动入口应无视设置拉一次，实得 " .. count_of("sync_remote") .. " 次")
txt = all_text()
check(txt:find("已选择") == nil, "同步进度不得退化成「已选择」打印")
check(txt:find("same") ~= nil, "手动同步必须回报判异结果，实得 " .. txt:sub(1, 200))
Config.set("progress_sync", true)

-- 7b) 「已下载」入口：真实 Downloaded.browse（跨章续读/删除入口的宿主）——空库=离线提示
reset_state()
keys("Down", "Down", "Press")               -- 第 3 项 → 已下载
ok, err = run_menu()
check(ok, "已下载入口应跑通，实得 " .. tostring(err))
check(count_of("dl_list_books") >= 1, "中键已下载必须进 Downloaded.browse")
check(frames_matching("暂无下载内容") >= 1, "空库应显示离线提示，实得 "
    .. frames_matching("暂无下载内容"))

-- 7c) 「运行状态」入口：状态屏（内存/堆/spool 占用/错误计数/app.log 尾部）
reset_state()
keys("Down", "Down", "Down", "Press",         -- 主菜单 → 设置
     "Down", "Down", "Down", "Down", "Down", "Down", "Down", "Down", "Down", "Press", -- 运行状态（可选项第 10 = Down×9）
     "Back", "Back")                            -- 状态屏任意键 → 设置返回 → 主菜单 Back 退出
ok, err = run_menu()
check(ok, "运行状态屏应跑通，实得 " .. tostring(err))
txt = all_text()
check(txt:find("运行状态", 1, true) ~= nil, "状态屏标题必须出现，实得 " .. txt:sub(1, 200))
check(txt:find("已下载: 0 本 / 0 章", 1, true) ~= nil, "spool 占用必须来自 Download.list_books")
check(txt:find("错误: 本次进程 0 / 累计 0", 1, true) ~= nil, "错误计数必须出现（Log.errors/累计）")
check(txt:find("app.log 尾部", 1, true) ~= nil, "log 尾部段落必须出现")

-- 8) 快捷菜单 → 下载全本：math.huge + 从第 1 章起；进度屏 3 秒限流；汇总来自 stats
reset_state()
reading_state()
reader_ret = { page = 3, total_pages = 9, action = "quickmenu" }
keys("Press", "Down", "Down", "Press")      -- 继续阅读 → 快捷菜单第 3 项
ok, err = run_menu()
check(ok, "下载全本应跑通，实得 " .. tostring(err))
local dl = call_of("dl_book")
check(dl and dl.count == math.huge and dl.from == 1,
    "全本 = 不设上限、从第 1 章起，实得 count=" .. tostring(dl and dl.count)
    .. " from=" .. tostring(dl and dl.from))
check(poll0_used, "取消必须用非阻塞轮询（阻塞轮询会把下载屏冻住）")
check(frames_matching("下载 %d/3") == 2,
    "3 章各隔 1 秒：全刷应只在首章与末章发生（2 次），实得 " .. frames_matching("下载 %d/3"))
check(all_text():find("成功 3 失败 0 / 共 3 章", 1, true) ~= nil,
    "汇总必须由 stats 出，实得 " .. (all_text():match("下载%a+: [^|]*") or "-"))

-- 9) 下载中按 Back：stats.cancelled → 文案必须说「已取消」，不得谎报完成
reset_state()
reading_state()
reader_ret = { page = 3, total_pages = 9, action = "quickmenu" }
poll0_key = "Back"
keys("Press", "Down", "Down", "Press")
ok, err = run_menu()
check(ok, "取消下载应跑通，实得 " .. tostring(err))
check(all_text():find("已取消", 1, true) ~= nil,
    "取消要如实回报，实得 " .. (all_text():match("已取消[^|]*") or "-"))

-- 10) 下载后面 5 章：起点是当前章之后一项
reset_state()
reading_state()
reader_ret = { page = 3, total_pages = 9, action = "quickmenu" }
keys("Press", "Down", "Down", "Down", "Press")   -- 快捷菜单第 4 项
ok, err = run_menu()
check(ok, "下载后 5 章应跑通，实得 " .. tostring(err))
dl = call_of("dl_book")
check(dl and dl.count == 5 and dl.from == 2,
    "后 5 章应从当前章（目录第 1 项）之后起，实得 count=" .. tostring(dl and dl.count)
    .. " from=" .. tostring(dl and dl.from))

-- 11) 已在最后一章：不许发起空下载，并说明原因
reset_state()
last_book_id = "B77"
last_rec = { chapter_idx = CAT[8].chapterIdx, page = 3, total_pages = 9 }
reader_ret = { page = 3, total_pages = 9, action = "quickmenu" }
keys("Press", "Down", "Down", "Down", "Press")
ok, err = run_menu()
check(ok, "末章下载分支应跑通，实得 " .. tostring(err))
check(count_of("dl_book") == 0,
    "末章时不该发起下载，实得发了 " .. count_of("dl_book") .. " 次")
check(all_text():find("已是最后一章", 1, true) ~= nil, "末章必须说明为什么没下")

-- 12) 下载目录失败：给原因，而不是"成功 0 失败 0"
reset_state()
reading_state()
reader_ret = { page = 3, total_pages = 9, action = "quickmenu" }
dl_result = { nil, "catalog failed: http 500", nil }
keys("Press", "Down", "Down", "Press")
ok, err = run_menu()
check(ok, "下载失败分支应跑通，实得 " .. tostring(err))
txt = all_text()
check(txt:find("下载失败", 1, true) ~= nil and txt:find("500", 1, true) ~= nil,
    "失败要带服务端原因，实得 " .. (txt:match("下载失败[^|]*") or "-"))
check(txt:find("成功 0 失败 0", 1, true) == nil, "失败时不许打印零计数")

-- 13) 设置 → 账号项（已登录态）=「退出账号」：确认后 Auth.logout，退出立即全屏生效
reset_state()
keys("Down", "Down", "Down", "Press",              -- 主菜单 → 设置
     "Down", "Down", "Down", "Down", "Down", "Down", "Press",   -- 账号项（可选项第 7 = Down×6）
     "Press")                                       -- 确认屏中键
ok, err = run_menu()
check(ok, "退出账号应跑通，实得 " .. tostring(err))
check(call_of("auth_logout") ~= nil, "确认后必须调 Auth.logout，实得 "
    .. tostring(count_of("auth_logout")))
txt = all_text()
check(txt:find("退出账号", 1, true) ~= nil, "已登录时同一位置必须显示「退出账号」")
check(txt:find("退出后需要重新扫码登录", 1, true) ~= nil, "退出是破坏性操作，必须先确认")
check(txt:find("已退出账号", 1, true) ~= nil, "退出要有回执，实得 " .. txt:sub(-200))
local post = last_frame_text()
check(post:find("测试号", 1, true) == nil, "退出后主菜单不得再显示账号名，末帧 "
    .. post:sub(1, 120))
check(post:find("扫码登录", 1, true) ~= nil, "退出后主菜单必须提供扫码登录入口")

-- 13b) 设置 → 账号项（登录失效态）：auth.json 还在（has_login=true）但续期结论已
--      expired → 同一位置必须翻成「扫码重新登录」并直进扫码，不得再叫人退出账号
--      （真机 11-28 实证：旧判据只看 has_login，离线态仍显示「退出账号」）
reset_state()
auth_status_ret = "离线·登录失效"
auth_login_ret = { name = "重连号" }
keys("Down", "Down", "Down", "Press",              -- 主菜单 → 设置
     "Down", "Down", "Down", "Down", "Down", "Down", "Press",   -- 账号项
     "Back")                                        -- 登录回执后退出设置收敛
ok, err = run_menu()
check(ok, "失效态账号项应跑通，实得 " .. tostring(err))
check(count_of("auth_logout") == 0, "失效态不得走退出账号流程，实得 "
    .. count_of("auth_logout"))
check(call_of("auth_login") ~= nil, "失效态账号项必须发起扫码登录")
check(call_of("draw_login_screen") ~= nil, "失效态扫码必须屏上出码")
txt = all_text()
check(txt:find("扫码重新登录", 1, true) ~= nil, "失效态同一位置必须显示「扫码重新登录」，实得 "
    .. txt:sub(1, 200))
check(txt:find("登录成功: 重连号", 1, true) ~= nil, "扫码登录成功要有回执，实得 " .. txt:sub(-200))

-- 14) 设置 → 账号项（未登录态）=「扫码重新登录」：显式发起出码，成功后同一位置
--     翻转为「退出账号」（两者同位不同态）
reset_state()
api_logged_in = false
auth_login_ret = { name = "新号" }
keys("Down", "Down", "Down", "Press",
     "Down", "Down", "Down", "Down", "Down", "Down", "Press",
     "Back")                                        -- 登录回执后退出设置 → 主菜单 Back 收敛
ok, err = run_menu()
check(ok, "扫码重新登录应跑通，实得 " .. tostring(err))
check(call_of("auth_login") ~= nil, "未登录时账号项必须发起扫码登录")
check(call_of("draw_login_screen") ~= nil, "扫码登录必须屏上出码")
txt = all_text()
check(txt:find("扫码重新登录", 1, true) ~= nil, "未登录时同一位置必须显示「扫码重新登录」")
check(txt:find("登录成功: 新号", 1, true) ~= nil, "登录成功要有回执，实得 " .. txt:sub(-200))
check(txt:find("退出账号", 1, true) ~= nil, "登录成功后同一位置应翻转为「退出账号」")
check(txt:find("测试号", 1, true) ~= nil, "登录后主菜单应显示新账号名")

-- 15) 书名根因：progress.title 是章节名（历史污染源——真机三本书的「已下载」被写成
--     「封面/序/书名页」），manifest 书名必须来自 manifest/shelf，不得再从 progress 抄
reset_state()
reading_state()
last_rec.title = "第3章"                    -- 污染形态：progress 记的是章节名
keys("Press")                                -- 继续阅读
ok, err = run_menu()
check(ok, "书名根因路径应跑通，实得 " .. tostring(err))
local sm = call_of("save_manifest")
check(sm ~= nil, "read_book 必须写 manifest")
check(sm.title == "B77真书名",
    "manifest 书名必须来自 manifest/shelf，不得用 progress 章节名「第3章」，实得 "
    .. tostring(sm and sm.title))
check(sm.author == "B77作者", "manifest 作者应保留（epub dc:creator 数据源），实得 "
    .. tostring(sm and sm.author))

-- 15b) 无 manifest 时退 shelf → 都没有才退 bookId（章节名在任何分支都不入 manifest）
reset_state()
reading_state()
last_rec.title = "第3章"
dl_manifest = nil                            -- 无 manifest → 走 shelf 查名
keys("Press")
ok, err = run_menu()
check(ok, "书名 shelf 回退应跑通，实得 " .. tostring(err))
sm = call_of("save_manifest")
check(sm ~= nil and sm.title == "B77",
    "无 manifest 且 shelf 无名时回退 bookId（绝不回退章节名），实得 "
    .. tostring(sm and sm.title))

-- 15c) manifest 题名本身就是章节名（真机污染形态：title_in_catalog 命中）→
--      manifest 分支作废，退 shelf 查名；嫌疑书名的 manifest 值一个字都不许进 manifest
reset_state()
reading_state()
last_rec.title = "第3章"
dl_manifest = { title = "第1章", author = nil }   -- 第1章 = CAT[1] 目录章名 → 嫌疑
shelf_books = { { bookId = "B77", title = "B77上架名", author = "上架作者" } }
keys("Press")
ok, err = run_menu()
check(ok, "嫌疑书名 shelf 回退应跑通，实得 " .. tostring(err))
sm = call_of("save_manifest")
check(sm ~= nil and sm.title == "B77上架名",
    "manifest 题名撞目录章名时必须退 shelf 真书名，实得 " .. tostring(sm and sm.title))
check(sm ~= nil and sm.author == "上架作者",
    "shelf 回退分支作者一并落盘，实得 " .. tostring(sm and sm.author))

-- 15d) manifest 题名与章名同形但已被 shelf 确认（title_ok，散文集《我为什么写作》
--      形态，真机探针实证）→ 直接采用 manifest 题名，确认位随 save_manifest 传下去
reset_state()
reading_state()
dl_manifest = { title = "第1章", author = "同形作者", title_ok = true }
keys("Press")
ok, err = run_menu()
check(ok, "title_ok 同形书名应跑通，实得 " .. tostring(err))
sm = call_of("save_manifest")
check(sm ~= nil and sm.title == "第1章",
    "title_ok 的 manifest 题名应直接采用（不退 shelf），实得 " .. tostring(sm and sm.title))
check(sm ~= nil and sm.title_ok == true,
    "书名确认位必须传给 save_manifest，实得 " .. tostring(sm and sm.title_ok))

-- 16) 已下载离线阅读跨章续读：读完一章 next_chapter 自动进下一已下载章并从第 1 页起，
--     每次离章都落盘进度（真机投诉：读完一章直接被踢回列表，下一章不加载）
reset_state()
reading_state()
dl_books = { { bookId = "B77", title = "B77真书名", chapters_total = 3,
               chapters_down = 2, bytes = 2048, last_download = 1 } }
dl_chs = {
    { chapterIdx = 10, chapterUid = "u10", title = "第10章", text = "正文十" },
    { chapterIdx = 12, chapterUid = "u12", title = "第12章", text = "正文十二" },
}
reader_ret_seq = {                       -- 两次 open 都 next_chapter → 打中末章边界
    { page = 5, total_pages = 9, action = "next_chapter" },
    { page = 2, total_pages = 9, action = "next_chapter" },
}
keys("Down", "Down", "Press",               -- 主菜单 → 已下载（第 3 项）
     "Down", "Down", "Press",                -- 书目：动作行 2 行在前，第 1 本书 = 第 3 行
     "Down", "Down", "Down", "Down", "Press") -- 章列表：动作行 4 行在前，第 10 章 = 第 5 行
ok, err = run_menu()
check(ok, "跨章续读应跑通，实得 " .. tostring(err))
local opens = {}
for _, c in ipairs(calls) do if c.f == "reader_open" then opens[#opens + 1] = c end end
check(#opens == 2, "next_chapter 应自动打开下一章（共 2 次 open），实得 " .. #opens)
check(opens[1] and opens[1].title == "第10章" and opens[1].start == 3,
    "首章应恢复进度页码（rec.page=3），实得 " .. tostring(opens[1] and opens[1].start))
check(opens[2] and opens[2].title == "第12章" and opens[2].start == 1,
    "续章必须从第 1 页起，实得 " .. tostring(opens[2] and opens[2].start)
    .. "/" .. tostring(opens[2] and opens[2].title))
check(reader_opts and reader_opts.book_total == 300,
    "离线续读也必须传全书页码口径给 reader，实得 "
    .. tostring(reader_opts and reader_opts.book_total))
check(reader_opts and reader_opts.quickmenu_off == true,
    "已下载入口阅读必须关快捷菜单（Menu=回本列表），实得 "
    .. tostring(reader_opts and tostring(reader_opts.quickmenu_off)))
local psets = {}
for _, c in ipairs(calls) do if c.f == "progress_set" then psets[#psets + 1] = c end end
check(#psets >= 2, "每次离章都要落盘进度，实得 " .. #psets .. " 次")
check(psets[1] and psets[1].idx == 10 and psets[1].page == 5 and psets[1].total == 9,
    "首章离章进度（ch10 p5/9）必须落盘，实得 "
    .. tostring(psets[1] and (psets[1].idx .. "/" .. psets[1].page .. "/" .. psets[1].total)))
check(psets[#psets] and psets[#psets].idx == 12 and psets[#psets].page == 2,
    "续章离章进度（ch12）必须落盘，实得 "
    .. tostring(psets[#psets] and (psets[#psets].idx .. "/" .. psets[#psets].page)))
check(all_text():find("已是最后一章（已下载范围）", 1, true) ~= nil,
    "已下载范围末章必须如实说明边界，不得静默回列表")

-- 16b) prev_chapter 跨章回退：负页码 = 上一章末页（reader.lua 约定），回退后进度照落
reset_state()
reading_state()
dl_books = { { bookId = "B77", title = "B77真书名", chapters_total = 3,
               chapters_down = 2, bytes = 2048, last_download = 1 } }
dl_chs = {
    { chapterIdx = 10, chapterUid = "u10", title = "第10章", text = "正文十" },
    { chapterIdx = 12, chapterUid = "u12", title = "第12章", text = "正文十二" },
}
reader_ret = { page = 2, total_pages = 9, action = "prev_chapter" }
keys("Down", "Down", "Press",               -- 主菜单 → 已下载（第 3 项）
     "Down", "Down", "Press",                -- 书目：动作行 2 行在前，第 1 本书 = 第 3 行
     "Down", "Down", "Down", "Down", "Down", "Press") -- 章列表第 6 行 = 第 12 章
ok, err = run_menu()
check(ok, "prev 跨章回退应跑通，实得 " .. tostring(err))
opens = {}
for _, c in ipairs(calls) do if c.f == "reader_open" then opens[#opens + 1] = c end end
check(#opens == 2, "prev_chapter 应回退打开上一章（共 2 次 open），实得 " .. #opens)
check(opens[1] and opens[1].title == "第12章" and opens[1].start == 1,
    "从章列表进入第 12 章应从第 1 页起，实得 "
    .. tostring(opens[1] and (opens[1].title .. "/" .. opens[1].start)))
check(opens[2] and opens[2].title == "第10章" and opens[2].start == -1,
    "回退上一章必须用负页码（上一章末页约定），实得 "
    .. tostring(opens[2] and (opens[2].title .. "/" .. opens[2].start)))
psets = {}
for _, c in ipairs(calls) do if c.f == "progress_set" then psets[#psets + 1] = c end end
check(psets[2] and psets[2].idx == 10 and psets[2].page == 2,
    "回退后的上一章离章进度必须落盘，实得 "
    .. tostring(psets[2] and (psets[2].idx .. "/" .. psets[2].page)))

-- 17) 单独删除：动作行前置到章列表顶部（真机 72 章的书里沉底的动作行等于不存在）
reset_state()
dl_books = { { bookId = "B77", title = "B77真书名", chapters_total = 3,
               chapters_down = 2, bytes = 2048, last_download = 1 } }
dl_chs = {
    { chapterIdx = 10, chapterUid = "u10", title = "第10章", text = "正文十" },
    { chapterIdx = 12, chapterUid = "u12", title = "第12章", text = "正文十二" },
}
keys("Down", "Down", "Press",
     "Down", "Down", "Press",                -- 书目：动作行 2 行在前，进入第 1 本书
     "Down", "Down", "Down", "Press",        -- 章列表第 4 行 = 删除本书下载
     "Press")                                -- 确认屏中键
ok, err = run_menu()
check(ok, "删除本书应跑通，实得 " .. tostring(err))
local dbook = call_of("dl_delete_book")
check(dbook ~= nil and dbook.id == "B77", "确认后必须删整书，实得 "
    .. tostring(dbook and dbook.id))
txt = all_text()
check(txt:find("删除本书下载", 1, true) ~= nil, "章列表必须看得见删除入口")
check(txt:find("删除《B77真书名》", 1, true) ~= nil, "破坏性确认必须写明书名")
check(txt:find("已删除本书", 1, true) ~= nil, "删除要有回执")

-- 17b) 书目层单本删除：动作行前置 + 目标=当前高亮书（label_fn 实时刷新）。
--      真机 11-28 实证：书目层只有批量删除，用户找不到单本删除。
reset_state()
dl_books = {
    { bookId = "B77", title = "甲书", chapters_total = 3, chapters_down = 2,
      bytes = 2048, last_download = 2 },
    { bookId = "B88", title = "乙书", chapters_total = 3, chapters_down = 1,
      bytes = 1024, last_download = 1 },
}
keys("Down", "Down", "Press",               -- 主菜单 → 已下载（第 3 项）
     "Press",                                 -- 第 1 行 = 「─ 删除单本书…」→ 选书列表
     "Down",                                  -- 选第 2 本（乙书）
     "Press",                                 -- → 确认屏
     "Press")                                 -- 确认屏中键
ok, err = run_menu()
check(ok, "书目层单本删除应跑通，实得 " .. tostring(err))
local dbook2 = call_of("dl_delete_book")
check(dbook2 ~= nil and dbook2.id == "B88",
    "选书列表必须删除所选书（乙书），实得 " .. tostring(dbook2 and dbook2.id))
txt = all_text()
check(txt:find("删除单本书", 1, true) ~= nil,
    "书目层必须看得见单本删除入口，实得 " .. txt:sub(1, 200))
check(txt:find("删除单本书 · 中键选择 Back 取消", 1, true) ~= nil,
    "选书列表必须可取消（Back），实得 " .. txt:sub(1, 200))
check(txt:find("删除《乙书》全部下载内容", 1, true) ~= nil,
    "确认屏必须写明目标书名")

-- 17c) 章列表「─ 整本下载」：全量 Download.book（幂等续传），汇总如实回报
reset_state()
dl_books = { { bookId = "B77", title = "B77真书名", chapters_total = 3,
               chapters_down = 2, bytes = 0, last_download = 1 } }
dl_chs = { { chapterIdx = 10, chapterUid = "u10", title = "第10章", text = "正文十" } }
keys("Down", "Down", "Press",               -- 主菜单 → 已下载（第 3 项）
     "Down", "Down", "Press",                -- 书目：动作行 2 行在前，第 1 本书 = 第 3 行
     "Down", "Press",                        -- 章列表第 2 行 = 整本下载
     "Back", "Back", "Back")                 -- 下载完回执 → 层2 → 层1 → 主菜单退出
ok, err = run_menu()
check(ok, "整本下载应跑通，实得 " .. tostring(err))
local dlb = call_of("dl_book")
check(dlb and dlb.count == math.huge and dlb.from == 1,
    "整本下载必须全量（count=inf from=1），实得 "
    .. tostring(dlb and (tostring(dlb.count) .. "/" .. tostring(dlb.from))))
txt = all_text()
check(txt:find("下载完成: 成功 3 失败 0 / 共 3 章", 1, true) ~= nil,
    "下载汇总必须如实回报，实得 " .. txt:sub(-260))

-- 17d) 章列表「─ 继续阅读」：直跳上次读到的章/页（无进度则如实提示）
reset_state()
reading_state()                             -- last_rec = ch10 p3
dl_books = { { bookId = "B77", title = "B77真书名", chapters_total = 3,
               chapters_down = 2, bytes = 2048, last_download = 1 } }
dl_chs = {
    { chapterIdx = 10, chapterUid = "u10", title = "第10章", text = "正文十" },
    { chapterIdx = 12, chapterUid = "u12", title = "第12章", text = "正文十二" },
}
reader_ret = { page = 5, total_pages = 9, action = "exit" }
keys("Down", "Down", "Press",               -- 主菜单 → 已下载
     "Down", "Down", "Press",                -- 书目第 3 行 = 第 1 本书
     "Press",                                -- 章列表第 1 行 = 继续阅读
     "Back", "Back", "Back")                 -- 阅读退出 → 层2 → 层1 → 主菜单
ok, err = run_menu()
check(ok, "继续阅读应跑通，实得 " .. tostring(err))
local ro_resume = call_of("reader_open")
check(ro_resume and ro_resume.title == "第10章" and ro_resume.start == 3,
    "继续阅读必须直跳进度章/页（第10章 p3），实得 "
    .. tostring(ro_resume and (ro_resume.title .. "/" .. tostring(ro_resume.start))))
check(reader_opts and reader_opts.quickmenu_off == true,
    "继续阅读也必须关快捷菜单（Menu=回本列表）")
check(count_of("dl_book") == 0, "继续阅读不得触发下载")

-- 18) rt 离章上报懒抽 psvts：缓存命中的会话没有 psvts（真机 11-23/11-24 实证
--     整场 NO-PSVTS、App 时长页不涨）。离章有余量时长时必须补抽，上报拿到的
--     必须是补抽后的 psvts；0 秒离章无上报内容，不得为此发网络。
reset_state()
reading_state()
dl_sess = { psvts = nil, perr = nil, tried = false }   -- 纯缓存会话形态
reader_ret = { page = 2, total_pages = 9, action = "exit", reading_seconds = 45 }
keys("Press")                            -- 继续阅读（第 1 项）
ok, err = run_menu()
check(ok, "缺 psvts 会话应跑通，实得 " .. tostring(err))
check(count_of("ensure_psvts") == 1, "有余量时长离章必须补抽一次 psvts，实得 "
    .. count_of("ensure_psvts"))
local srs = {}
for _, c in ipairs(calls) do if c.f == "send_reading" then srs[#srs + 1] = c end end
check(srs[1] and srs[1].psvts == "ps2", "离章上报必须拿到补抽后的 psvts，实得 "
    .. tostring(srs[1] and srs[1].psvts))
check(srs[1] and srs[1].secs == 45, "余量时长必须原样交给上报，实得 "
    .. tostring(srs[1] and srs[1].secs))

-- 18b) tick 路径懒抽：tick 只在 ≥30s 真实停留时触发，首 tick 补抽一次，
--      同会话后续 tick 不得再发网络（tried 单次语义）。
reset_state()
reading_state()
dl_sess = { psvts = nil, perr = nil, tried = false }
reader_ret = { page = 1, total_pages = 9, action = "exit", reading_seconds = 0 }
keys("Press")
ok, err = run_menu()
check(ok, "0 秒离章应跑通，实得 " .. tostring(err))
check(count_of("ensure_psvts") == 0, "0 秒离章无上报内容，不得补抽，实得 "
    .. count_of("ensure_psvts"))
local tick = reader_on_tick
check(tick ~= nil, "reader.open 应回传 on_tick 闭包")
tick(3, 9, 30)
tick(5, 9, 30)
check(count_of("ensure_psvts") == 1, "首 tick 补抽一次，第二 tick 不得再发网络，实得 "
    .. count_of("ensure_psvts"))
local sends = {}
for _, c in ipairs(calls) do if c.f == "report_send" then sends[#sends + 1] = c end end
check(sends[1] and sends[1].psvts == "ps2", "tick 上报必须带补抽到的 psvts，实得 "
    .. tostring(sends[1] and sends[1].psvts))
check(sends[2] and sends[2].psvts == "ps2", "第二 tick 用会话里已填的 psvts，实得 "
    .. tostring(sends[2] and sends[2].psvts))
check(sends[1] and sends[1].page == 3 and sends[2] and sends[2].page == 5,
    "tick 上报的页码应是触发翻页那一页")

-- 19) 删除失败必须报失败：delete_book 返回 false 时旧代码照报「已删除本书」，
--     用户以为清干净了，重扫却发现书还在。
reset_state()
dl_books = { { bookId = "B99", title = "删不掉", chapters_total = 1,
               chapters_down = 1, bytes = 10, last_download = 1 } }
dl_delete_ok = false
keys("Down", "Down", "Press",          -- 主菜单 → 已下载
     "Press", "Down", "Press",         -- 单本删除 → 选书 → 确认
     "Press")
ok, err = run_menu()
check(ok, "删除失败路径应跑通，实得 " .. tostring(err))
txt = all_text()
check(txt:find("删除失败", 1, true) ~= nil, "删除失败必须给出失败回执")
check(txt:find("已删除本书", 1, true) == nil, "删除失败不得报成功")

-- 20) 提示测宽失败（face 刚换掉）不得崩：font_width 返回 nil,err 时降级估算。
reset_state()
reading_state()
font_width_nil = true
keys("Press")                          -- 继续阅读 → 章间 corner_hint
ok, err = run_menu()
check(ok, "font_width 返 nil 时章间提示应降级而非崩溃，实得 " .. tostring(err))
font_width_nil = false

------------------------------------------------------------------ 还原
setmetatable(_G, nil)
for n, v in pairs(saved_loaded) do package.loaded[n] = v end
Config.PATH = "/mnt/us/weread/data/config.json"
package.loaded.fonts = nil          -- 丢弃被改过 probe 的实例；下份测试 require 到原件
os.remove(CFG)
_G.wr = nil
_G.SMOKE = nil

print("menu_ui done: " .. (fails == 0 and "ALL PASS" or "FAILS=" .. fails)
    .. " (fails=" .. fails .. ")")
return fails
