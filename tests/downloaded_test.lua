-- downloaded.lua 纯函数层的主机测（_chapter_entries / _backfill，UI 循环不入测）。
--
-- 为什么值得写：层2解包 bug（把 {label, chapter} 包装表直接当章数据用，nil text
-- 传进 Reader.open 崩掉整个应用——真机 reader.lua:105 实证）就是"标签与数据的
-- 包装"没有测试钉住导致的。回填逻辑则钉住筛选/查名/降级三件事。
--
-- 契约：suite 返回失败计数（勿 os.exit）。

local fails = 0

-- 桩隔离：run.lua 单进程顺序跑全部套件。下载/阅读等模块必须在 require
-- downloaded 之前替换（downloaded.lua 在加载期捕获模块引用）；api 是原地改写，
-- 要按函数粒度还原。套件中途出错也必须还原（pcall 兜底），否则污染后续套件。
local saved_api_funcs = {}
local saved_loaded = {}
local function install_stubs()
    for _, name in ipairs({ "auth", "log", "download", "progress", "reader", "fonts", "downloaded" }) do
        saved_loaded[name] = package.loaded[name]
    end
    package.loaded.auth = { clear_screen = function() end }
    package.loaded.log = {
        info = function() end, error = function() end, debug = function() end,
        tail = function() return {} end, error_count = function() return 0 end, errors = 0,
    }
    package.loaded.progress = { stubs = true }
    package.loaded.reader = { stubs = true }
    package.loaded.fonts = { stubs = true }
    local Api = package.loaded.api or require("api")
    saved_api_funcs.get_shelf = Api.get_shelf
    saved_api_funcs.has_login = Api.has_login
end
local function restore_stubs()
    for name, v in pairs(saved_loaded) do
        if v == nil then package.loaded[name] = nil else package.loaded[name] = v end
    end
    local Api = package.loaded.api
    for k, v in pairs(saved_api_funcs) do
        if v == nil then Api[k] = nil else Api[k] = v end
    end
end

local DL
local function run()
    install_stubs()
    package.loaded.download = { fetch_catalog = function() return nil, "stub" end,
        save_manifest = function() return true end }
    package.loaded.downloaded = nil
    DL = require("downloaded")

    local function check(cond, msg)
        if not cond then
            print("FAIL downloaded_test: " .. msg)
            fails = fails + 1
        end
    end

    ---------------------------------------------------------------- _chapter_entries

    local chs = {
        { chapterIdx = 2, chapterUid = "u2", title = "第二章", text = "正文二" },
        { chapterIdx = 1, chapterUid = "u1", title = "第一章", text = "正文一" },
    }
    local entries = DL._chapter_entries(chs)
    check(#entries == 2, "应生成两条包装表，实得 " .. #entries)
    check(entries[1].label == "2. 第二章", "label 用于列表显示")
    check(entries[1].chapter == chs[1], "chapter 必须指向原章数据（解包 bug 回归钉）")
    check(entries[1].chapter.text == "正文二", "取章正文必须走 .chapter.text")

    ---------------------------------------------------------------- _backfill

    local calls = {}
    package.loaded.download.fetch_catalog = function(id)
        calls[#calls + 1] = { f = "catalog", id = id }
        return { { chapterIdx = 1, chapterUid = "u1", title = "一", wordCount = 1 } }
    end
    package.loaded.download.save_manifest = function(id, title, chs2, author)
        calls[#calls + 1] = { f = "save", id = id, title = title, n = #chs2, author = author }
        return true
    end
    local Api = require("api")

    -- 1) 全部有 manifest（chapters_total>0）→ 不回填
    Api.has_login = function() return true end
    Api.get_shelf = function() error("不该触发 shelf") end
    local n = DL._backfill({ { bookId = "101", title = "书A", chapters_total = 5 } }, nil)
    check(n == 0, "无缺 manifest 的书不应触发回填，实得 " .. n)

    -- 2) 有缺 → shelf 查名 + catalog 拉目录 + save_manifest
    calls = {}
    Api.get_shelf = function()
        calls[#calls + 1] = { f = "shelf" }
        return { books = {
            { bookId = "202", title = "盲视" },
            { bookId = "303", title = "游隼" },
        } }
    end
    n = DL._backfill({
        { bookId = "202", title = "202", chapters_total = 0, chapters_down = 3 },
        { bookId = "303", title = "303", chapters_total = 0, chapters_down = 1 },
    }, nil)
    check(n == 2, "两本书都应回填成功，实得 " .. n)
    local saved = {}
    for _, c in ipairs(calls) do
        if c.f == "save" then saved[c.id] = c end
    end
    check(saved["202"] and saved["202"].title == "盲视" and saved["202"].n == 1,
        "书名应来自 shelf 且 manifest 含目录")
    check(saved["303"] and saved["303"].title == "游隼", "第二本也应回填")

    -- 2b) 章数齐全但标题就是 bookId（真机 CB_ 书的形态）→ 也要回填
    calls = {}
    Api.get_shelf = function()
        return { books = { { bookId = "CB_2H6Btest", title = "图片书" } } }
    end
    n = DL._backfill({ { bookId = "CB_2H6Btest", title = "CB_2H6Btest",
                         chapters_total = 72, chapters_down = 72 } }, nil)
    check(n == 1, "标题缺失（=bookId）即使章数齐全也应回填，实得 " .. n)
    local saved_cb
    for _, c in ipairs(calls) do if c.f == "save" then saved_cb = c end end
    check(saved_cb and saved_cb.title == "图片书", "应写入 shelf 里的真书名")

    -- 2c) 嫌疑书名（manifest 书名与自己的章节同名——progress.title 污染的史前形态，
    --     真机三本书显示成「封面/序/书名页」）→ 同样触发回填自愈，并写入作者
    calls = {}
    Api.get_shelf = function()
        return { books = { { bookId = "606", title = "真正的书名", author = "某作者" } } }
    end
    n = DL._backfill({ { bookId = "606", title = "封面", chapters_total = 3,
                         chapters_down = 3, title_suspect = true } }, nil)
    check(n == 1, "嫌疑书名应触发回填自愈，实得 " .. n)
    local healed
    for _, c in ipairs(calls) do if c.f == "save" then healed = c end end
    check(healed and healed.title == "真正的书名" and healed.author == "某作者",
        "自愈必须写 shelf 书名与作者，实得 "
        .. tostring(healed and (healed.title .. "/" .. tostring(healed.author))))

    -- 2d) 合法同形书名（书名=章名，散文集《我为什么写作》，真机探针实证）：shelf
    --     确认的书名回填必须带 title_ok 确认位——否则嫌疑标记每轮 browse 重算、
    --     每次进「已下载」都白跑 shelf+catalog 两趟网络
    package.loaded.download.save_manifest = function(id, title, chs2, author, title_ok)
        calls[#calls + 1] = { f = "save", id = id, title = title, n = #chs2,
            author = author, title_ok = title_ok }
        return true
    end
    calls = {}
    Api.has_login = function() return true end
    Api.get_shelf = function()
        return { books = { { bookId = "707", title = "我为什么写作",
                             author = "乔治·奥威尔" } } }
    end
    n = DL._backfill({ { bookId = "707", title = "我为什么写作", chapters_total = 3,
                         chapters_down = 3, title_suspect = true } }, nil)
    check(n == 1, "同形嫌疑书仍应触发一次自愈（写确认位），实得 " .. n)
    local healed2
    for _, c in ipairs(calls) do if c.f == "save" then healed2 = c end end
    check(healed2 and healed2.title_ok == true,
        "自愈写入必须带 shelf 确认位 title_ok=true，实得 "
        .. tostring(healed2 and tostring(healed2.title_ok)))
    -- 确认位落盘后 list_books 不再报嫌疑（见 download_list_test 7e）→ 不再进回填名单
    calls = {}
    Api.get_shelf = function() error("已确认书名不该再触网回填") end
    n = DL._backfill({ { bookId = "707", title = "我为什么写作", chapters_total = 3,
                         chapters_down = 3, title_suspect = false } }, nil)
    check(n == 0, "已确认的书不得再触发回填，实得 " .. n)

    -- 3) shelf 查不到的书 → 跳过（保留 id 显示，不写坏 manifest）
    calls = {}
    Api.get_shelf = function() return { books = {} } end
    n = DL._backfill({ { bookId = "404", title = "404", chapters_total = 0 } }, nil)
    check(n == 0, "shelf 查不到名应跳过，实得 " .. n)
    local touched = false
    for _, c in ipairs(calls) do if c.f == "save" then touched = true end end
    check(not touched, "查不到名不得写 manifest")

    -- 4) 未登录 → 直接跳过（离线浏览不因回填不可用）
    Api.has_login = function() return false end
    Api.get_shelf = function() error("未登录不该触网") end
    n = DL._backfill({ { bookId = "505", title = "505", chapters_total = 0 } }, nil)
    check(n == 0, "未登录应跳过回填，实得 " .. n)
end

local ok, err = pcall(run)
restore_stubs()
if not ok then
    print("RUN-FAIL downloaded_test: " .. tostring(err))
    fails = fails + 1
end

print("downloaded_test done: " .. (fails == 0 and "ALL PASS" or "FAILS=" .. fails) .. " (fails=" .. fails .. ")")
return fails
