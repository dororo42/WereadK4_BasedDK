-- 接手审查批回归：8 个已核实缺陷的主机侧护栏。
--
-- 为什么值得写：这些缺陷的共同点是「代码看着对、真机才现形」——缓存签名漏一个设置
-- 就永远拿旧页数；续期换了盘上凭据却拿旧 Cookie 重试；路径 sanitize 只在一半调用点；
-- 图片标记名与落盘名不同源；检查连接把 expired 结论抹掉；删除失败报成功；标题按字节
-- 截断劈开 UTF-8；提示测宽失败即崩。全部是可注入的纯逻辑缝，主机可完整钉住。
--
-- 契约：suite 返回失败计数（勿 os.exit）；与同进程其它 suite 互不污染。

package.path = "src/lua/lib/?.lua;src/lua/?.lua;tests/?.lua;" .. package.path

-- 本套件排在 menu_ui 之后：那套把若干模块换成严格桩，按自己的 saved_loaded 还原。
-- 这里必须拿真实模块（AUTH_PATH 等字段桩里没有），不能复用被污染的 package.loaded。
for _, name in ipairs({ "api", "auth", "config", "download", "html_text",
                       "reader", "pathsafe", "shard" }) do
    package.loaded[name] = nil
end

local fails = 0
local function check(cond, msg)
    if not cond then
        print("FAIL takeover_fixes: " .. msg)
        fails = fails + 1
    end
end

local DIR = "/tmp/wr_takeover_test_" .. tostring(os.time())
os.execute("rm -rf '" .. DIR .. "'")
os.execute("mkdir -p '" .. DIR .. "'")

local Config = require("config")
local saved_config_path = Config.PATH
Config.PATH = DIR .. "/config.json"

local Api = require("api")
local saved_auth_path = Api.AUTH_PATH
Api.AUTH_PATH = DIR .. "/auth.json"

local Auth = require("auth")
local Json = require("json")
local WeRead = require("protocol")

---------------------------------------------------------------- 1) 页码缓存签名

-- 字体/上下边距都改变每页行数（reader.lua:272/264），签名必须跟着变，否则
-- 换设置后 pages.json 的旧页数会继续进 book_page_pos（且污染 wpp 自校准）。
do
    package.loaded.download = nil
    local Download = require("download")
    Download.SPOOL = DIR .. "/books"
    local function write_cfg(t)
        local f = assert(io.open(Config.PATH, "w"))
        f:write(Json.encode(t))
        f:close()
    end
    local base = { font_size = 22, line_factor = 1.54, margin_x = 30,
        margin_top = 24, font_path = "/fonts/a.ttf" }
    write_cfg(base)
    Download.record_chapter_pages("P1", 2, 9)
    local CHS = { { chapterIdx = 1, wordCount = 350 },
        { chapterIdx = 2, wordCount = 700 } }
    local a = Download.book_page_pos("P1", CHS, 2)
    -- ch2 真值 9 + wc=700 → wpp=700/9≈77.8；ch1 est=floor(350/77.8+0.5)=5 → 5+9=14
    check(a.total == 14, "基线真值应生效，实得 " .. tostring(a.total))

    local variants = {
        margin_top = { font_size = 22, line_factor = 1.54, margin_x = 30,
            margin_top = 32, font_path = "/fonts/a.ttf" },
        font_path = { font_size = 22, line_factor = 1.54, margin_x = 30,
            margin_top = 24, font_path = "/fonts/b.ttf" },
    }
    for name, cfg in pairs(variants) do
        write_cfg(cfg)
        local b = Download.book_page_pos("P1", CHS, 2)
        check(b.total ~= a.total,
            "改 " .. name .. " 后旧页数缓存必须失效（总数应变），实得 " .. tostring(b.total))
    end
    write_cfg(base)
end

---------------------------------------------------------------- 2) save_chapter 路径护栏

do
    package.loaded.download = nil
    local Download = require("download")
    Download.SPOOL = DIR .. "/books"
    local bad = "123 45'x"
    local written = Download.save_chapter(bad, 1, "标题", "正文")
    check(type(written) == "string" and written ~= "",
        "含空格/引号的 bookId 也应能落盘（mkdir 与 io.open 必须同一路径口径），实得 "
            .. tostring(written))
    check(Download.read_chapter(bad, 1) == "正文", "写入后应能按同一 id 回读")
end

---------------------------------------------------------------- 3) 续期后重试必须用新 Cookie

do
    package.loaded.download = nil
    local Download = require("download")
    local saved_renew = Auth.renew
    local saved_load_auth = Api.load_auth
    local seen = {}
    local jar = { cookies = { wr_skey = "OLDKEY" } }
    Api.load_auth = function() return jar end
    Auth.renew = function()
        jar = { cookies = { wr_skey = "NEWKEY" } } -- 模拟 renew 把新 key 原子写盘
        return "replaced"
    end
    local shard_b64 = "QUJD" .. string.rep("A", 32)
    local e0_body = '{"bookId":"b1"}'
    wr = {
        http_req = function(opts)
            local h = opts.headers or {}
            seen[#seen + 1] = { url = opts.url, cookie = h.Cookie }
            if tostring(opts.url):find("e_0", 1, true) then
                return e0_body, 200
            end
            if tostring(opts.url):find("t_0", 1, true) then
                -- 第一次 200+空 = 会话失效形态；续期后非空。
                return (#seen <= 2) and "" or shard_b64, 200
            end
            return nil, 500
        end,
    }
    local Shard = require("shard")
    local saved_decode = Shard.decode_shards
    Shard.decode_shards = function() return "正文" end
    -- fetch_chapter_text 有两条空的 t_0 重试分支：e_0 带 bookId（txt 书）与 e_0="{}"。
    -- 两条都要钉：早先只在第一处 reload_auth，第二处仍拿旧 key（变异 T4 存活过）。
    for _, scenario in ipairs({ '{"bookId":"b1"}', "{}" }) do
        e0_body = scenario
        seen = {}
        jar = { cookies = { wr_skey = "OLDKEY" } }
        local text, err = Download.fetch_chapter_text("b1", "u1", "psvts")
        check(type(text) == "string", "续期后重试应拿到正文（e0=" .. scenario .. "），实得 "
            .. tostring(err))
        local first, second
        for _, r in ipairs(seen) do
            if tostring(r.url):find("t_0", 1, true) then
                if not first then first = r.cookie
                elseif not second then second = r.cookie end
            end
        end
        check(first and second, "e0=" .. scenario .. " 应观察到两次 t_0 请求")
        check(first and first:find("OLDKEY", 1, true) ~= nil,
            "首次请求带旧 Cookie（e0=" .. scenario .. "），实得 " .. tostring(first))
        check(second and second:find("NEWKEY", 1, true) ~= nil,
            "e0=" .. scenario .. " 续期后重试必须带新 Cookie（旧代码仍带 OLDKEY），实得 "
                .. tostring(second))
    end
    Shard.decode_shards = saved_decode
    Auth.renew = saved_renew
    Api.load_auth = saved_load_auth
    _G.wr = nil
end

---------------------------------------------------------------- 4) 图片标记名与落盘名同源

do
    local HtmlText = require("html_text")
    package.loaded.download = nil
    local Download = require("download")
    local raw = '<img src="https://res.weread.qq.com/wrepub/img%20a.jpg"/>'
    local text = HtmlText.to_text(raw)
    local name = text:match("\1IMG:([^\1]+)\1")
    check(name == "img_20a.jpg",
        "标记名应与落盘名（path_safe）同源，实得 " .. tostring(name))
    local urls = Download.image_urls_from_raw(raw)
    check(urls[name] ~= nil, "按标记名应能取到该图 URL（键集合: "
        .. (function() local s = "" for k in pairs(urls) do s = s .. k .. "," end return s end)() .. ")")
end

---------------------------------------------------------------- 5) 检查连接不得抹掉 expired 结论

do
    local saved_load = Api.load_auth
    Api.load_auth = function() return { cookies = { wr_skey = "k" } } end  -- 无 wr_rt
    Auth.last_renew_result = "expired"
    local res = Auth.renew(true)
    check(res == "no-refresh", "无 refreshToken 应返回 no-refresh，实得 " .. tostring(res))
    check(Auth.last_renew_result == "expired",
        "探测无结论时不得抹掉既有 expired（菜单会翻转成退出账号），实得 "
            .. tostring(Auth.last_renew_result))
    Auth.last_renew_result = nil
    Api.load_auth = saved_load
end

---------------------------------------------------------------- 6) 页脚标题 UTF-8 安全截断

do
    local title = string.rep("标", 40)          -- 每字 3 字节
    local max_bytes = 10                        -- 必然从汉字中间切断
    local clipped = WeRead.utf8_substr(title, math.floor(max_bytes / 3))
    check(#clipped <= max_bytes and clipped ~= "",
        "UTF-8 前缀裁剪应非空且不超预算，实得 " .. #clipped .. " 字节")
    -- reader 页脚用的裁剪函数必须给出同样的完整字符边界（见 Reader._clip_utf8_bytes）
    package.loaded.reader = nil
    local Reader = require("reader")
    local rc = Reader._clip_utf8_bytes(title, max_bytes)
    check(#rc <= max_bytes and rc ~= "", "页脚标题裁剪应非空且不超预算，实得 " .. #rc)
    check(WeRead.utf8_substr(rc, 100) == rc,
        "页脚标题不得出现半个 UTF-8 字符，实得 " .. tostring(#rc) .. " 字节")
end

---------------------------------------------------------------- 7) 标题测宽失败不得崩

-- 该缝在 menu.corner_hint；menu.lua 是无模块脚本，这里只钉 Reader 侧同类容错契约
-- （font_width 返回 nil 时降级为字节估算），menu_ui_test 另有本章提示用例。
do
    package.loaded.reader = nil
    local Reader = require("reader")
    local ok = pcall(function()
        Reader._hint_width(function() return nil end, "加载章节")
    end)
    check(ok, "font_width 返回 nil 时应降级估算而不是崩")
    check(Reader._hint_width(function() return nil end, "加载章节") == #("加载章节") * 10,
        "降级宽度应按 10px/字节估算")
end

---------------------------------------------------------------- 收尾

Config.PATH = saved_config_path
Api.AUTH_PATH = saved_auth_path
os.execute("rm -rf '" .. DIR .. "'")
print("takeover_fixes done: " .. (fails == 0 and "ALL PASS" or ("FAILS=" .. fails)))
return fails
