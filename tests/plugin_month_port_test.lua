-- 12-15~12-18 插件 v9.16 回灌回归：三项与 KOReader 宿主无关的同构缺口。
--
-- 依据（/home/doro/reports/）：
--   weread-K4-登录状态提示假阳性修复-2026-12-17.md（succ=1 无 Set-Cookie → stale）
--   weread-K4-书架同步修复结果-2026-12-15.md（2xx 错误载荷不得覆盖书架缓存）
--   weread-K4-近期审查修复结果-2026-12-15.md（EPUB OPF manifest/spine 交叉校验）
--
-- 契约：suite 返回失败计数；桩须还原。

package.path = "src/lua/lib/?.lua;src/lua/?.lua;tests/?.lua;" .. package.path

for _, name in ipairs({ "api", "auth", "config", "download", "epub", "log", "pathsafe", "shelf" }) do
    package.loaded[name] = nil
end

local fails = 0
local function check(cond, msg)
    if not cond then
        print("FAIL plugin_month: " .. msg)
        fails = fails + 1
    end
end

local Config = require("config")
Config.PATH = "/tmp/wr_plugin_month_config.json"
local Api = require("api")
Api.AUTH_PATH = "/tmp/wr_plugin_month_auth.json"

---------------------------------------------------------------- 1) 续期分类：无 Set-Cookie = stale

do
    local Auth = require("auth")
    local long = string.rep("k", Auth.RENEW_MIN_SKEY_LEN)
    -- 真机 K4：HTTP 200 + succ=1 + 服务端没回 Set-Cookie —— 不是会话死亡，只是没换 key。
    local stale = Auth.classify_renewal({ reached = true, http_status = 200,
        succ = true, new_skey = nil, had_set_cookie = false })
    check(stale == "stale", "succ=1 且无 Set-Cookie 应判 stale（不是 expired），实得 " .. tostring(stale))

    -- 明确回了 Set-Cookie 却没有可用 key：才是真的过期（旧行为保留）
    local expired = Auth.classify_renewal({ reached = true, http_status = 200,
        succ = true, new_skey = nil, had_set_cookie = true })
    check(expired == "expired", "有 Set-Cookie 但无可用 skey 仍应 expired，实得 " .. tostring(expired))

    local short = Auth.classify_renewal({ reached = true, http_status = 200,
        succ = true, new_skey = "short", had_set_cookie = true })
    check(short == "expired", "短 skey 仍应 expired，实得 " .. tostring(short))

    local replaced = Auth.classify_renewal({ reached = true, http_status = 200,
        succ = true, new_skey = long, had_set_cookie = true })
    check(replaced == "replaced", "有可用 skey 仍应 replaced，实得 " .. tostring(replaced))

    -- stale 不应计认证失败；replaced 清计数
    local saved = Auth.auth_strikes
    Auth.auth_strikes = 1
    Auth.note_renew_result("stale", false)
    check(Auth.auth_strikes == 0, "stale 应清认证疑点，实得 " .. tostring(Auth.auth_strikes))
    Auth.auth_strikes = saved
end

---------------------------------------------------------------- 2) 书架响应 fail-closed

do
    package.loaded.shelf = nil
    local Shelf = require("shelf")
    local valid = Shelf.valid_books_payload
    check(type(valid) == "function", "应有纯函数 valid_books_payload")
    if type(valid) == "function" then
        local ok_books = valid({ books = { { bookId = "a" } } })
        check(type(ok_books) == "table" and #ok_books == 1, "正常 books 应通过")

        local empty = valid({ books = {} })
        check(type(empty) == "table" and #empty == 0, "空书架（无错误）应通过")

        local err1 = valid({ errCode = -2012, books = { { bookId = "a" } } })
        check(err1 == nil, "errCode 非 0 的 2xx 载荷不得当作书架")

        local err2 = valid({ errcode = -2012, books = {} })
        check(err2 == nil, "errcode 小写变体同样拒绝")

        local err3 = valid({ books = { bookId = "a" } })
        check(err3 == nil, "books 是纯 map 时拒绝（不得伪装成书架）")
        local err4 = valid({ books = { [1] = { bookId = "a" }, [2] = { bookId = "b" },
                                       bookId = "noise" } })
        check(err4 == nil, "books 混入字符串键时拒绝（#books 仍等于数字键数，会放行）")
    end
end

---------------------------------------------------------------- 3) EPUB OPF 引用交叉校验

do
    package.loaded.download = {
        read_raw = function() return "<p>正文</p>" end,
        read_chapter = function() return "正文" end,
        asset_dir = function() return "/tmp/nothing" end,
    }
    package.loaded.log = {
        info = function() end, error = function() end, debug = function() end,
        tail = function() return {} end, error_count = function() return 0 end, errors = 0,
    }
    local Epub = require("epub")
    local CHS = { { chapterIdx = 1, chapterUid = "u1", title = "第一章" },
                  { chapterIdx = 2, chapterUid = "u2", title = "第二章" } }
    local opf = Epub.build_opf("B1", "t", "a", CHS, {})
    local entries = {
        mimetype = "application/epub+zip",
        ["META-INF/container.xml"] = Epub.CONTAINER,
        ["OEBPS/content.opf"] = opf,
        ["OEBPS/nav.xhtml"] = Epub.build_nav("t", CHS),
        ["OEBPS/toc.ncx"] = Epub.build_ncx("B1", "t", CHS),
        ["OEBPS/style.css"] = Epub.CSS,
        ["OEBPS/text/chapter-001.xhtml"] = "<p>一</p>",
        ["OEBPS/text/chapter-002.xhtml"] = "<p>二</p>",
    }
    check(Epub.verify_entries(entries, CHS, {}) == nil, "齐全条目应通过 OPF 交叉校验")

    -- manifest/spine 少一章：旧 verify_entries 只看 href，放行缺 spine 的残包
    local bad = opf:gsub('<itemref idref="c2"/>', "")
    entries["OEBPS/content.opf"] = bad
    check(Epub.verify_entries(entries, CHS, {}) ~= nil,
        "spine 少一章必须拒绝发布（插件 12-15 single-chapter EPUB 同构）")
    entries["OEBPS/content.opf"] = opf
end

os.remove("/tmp/wr_plugin_month_config.json")
os.remove("/tmp/wr_plugin_month_auth.json")
print("plugin_month done: " .. (fails == 0 and "ALL PASS" or ("FAILS=" .. fails)))
return fails
