-- 12-13/12-14 插件报告回灌回归：三项与 KOReader 宿主无关的同构缺口。
--
-- 依据：
--   reports/weread_K4.koplugin_报告核实与修复处理结果_2026-12-13.md
--     BUG-03（正文读失败回退空串 + EOCD 只验条目数 ⇒ 可发布缺图/空正文 EPUB）
--     BUG-06（32 键上限阻止已有 Cookie 更新 ⇒ 轮换 wr_skey 失败 → 被迫重扫）
--   reports/weread-K4-代码评估修复结果-2026-12-14.md
--     main.lua 全局 randomseed 扰动 ⇒ DK protocol.lua 模块加载期 math.randomseed
--
-- 契约：suite 返回失败计数（勿 os.exit）；suite 内桩须还原。

package.path = "src/lua/lib/?.lua;src/lua/?.lua;tests/?.lua;" .. package.path

for _, name in ipairs({ "api", "auth", "config", "download", "epub", "log", "pathsafe" }) do
    package.loaded[name] = nil
end

local fails = 0
local function check(cond, msg)
    if not cond then
        print("FAIL report_port: " .. msg)
        fails = fails + 1
    end
end

---------------------------------------------------------------- 1) EPUB 发布完整性

do
    local reads, assets = {}, {}
    local saved_download = {
        read_raw = function(b, u) return reads[u] end,
        read_chapter = function(b, i) return reads["ch" .. i] end,
        asset_dir = function() return "/tmp/wr_report_port_assets" end,
    }
    package.loaded.download = saved_download
    package.loaded.log = {
        info = function() end, error = function() end, debug = function() end,
        tail = function() return {} end, error_count = function() return 0 end, errors = 0,
    }
    local Epub = require("epub")
    Epub.EXPORT_DIR = "/tmp/wr_report_port_export"
    os.execute("mkdir -p '" .. Epub.EXPORT_DIR .. "'")
    local zip_calls = {}
    _G.wr = { zip_write = function(path, entries)
        zip_calls[#zip_calls + 1] = { path = path, entries = entries }
        -- 造出一个能过现有「mimetype 首条」自检的最小头（真正的完整性校验在新 verify）
        -- 38 字节：4 魔数 + 26 零 + 8 "mimetype"（自检在 offset 31 找 mimetype）
        local h = "PK\3\4" .. string.rep("\0", 26) .. "mimetype" .. "\0"
        local f = io.open(path, "wb")
        if f then f:write(h) f:close() end
        return true
    end }

    local CHS = { { chapterIdx = 1, chapterUid = "u1", title = "第一章" },
                  { chapterIdx = 2, chapterUid = "u2", title = "第二章" } }
    reads.u1 = "<p>第一章正文</p>"
    reads.ch2 = "第二章正文"
    -- 1a) 全部正文/资产齐全 → 正常发布（回归护栏：别把能导出的书也拦掉）
    assets["u2.jpg"] = "IMG"
    package.loaded.download.read_chapter = function(b, i)
        if i == 2 then return "第二章正文" end
        return nil
    end
    -- 资产读取靠 asset_dir 下真实文件；造一个
    os.execute("mkdir -p /tmp/wr_report_port_assets")
    local af = io.open("/tmp/wr_report_port_assets/u2.jpg", "w")
    if af then af:write("IMG") af:close() end

    local path, err = Epub.export("B1", CHS, "测试书", "作者")
    check(type(path) == "string", "齐全时应导出成功（zip 自检用 Lua 5.1 合法转义），实得 " .. tostring(err))
    check(#zip_calls == 1, "齐全时应实际写一次 zip，实得 " .. #zip_calls)

    -- 1d) UTF-8 BOM 必须在剥标签前去掉（\xEF\xBB\xBF 在 Lua 5.1 是字面量，BOM 泄漏成怪字形）
    local HtmlText = require("html_text")
    local bom = string.char(0xEF, 0xBB, 0xBF)
    check(HtmlText.to_text(bom .. "<p>正文</p>") == "正文",
        "UTF-8 BOM 应被剥掉（当前 \\xNN 写法在 Lua 5.1 无效）")

    -- 1b) 缺资产（正文里 <img src> 指向书内不存在的图）→ 必须拒绝发布
    zip_calls = {}
    reads.u1 = '<p>正文<img src="../Images/missing.png"/></p>'
    reads.ch2 = "第二章正文"
    local p2, e2 = Epub.export("B2", CHS, "缺图书", "作者")
    check(p2 == nil and type(e2) == "string",
        "缺图必须拒绝发布（旧代码只 Log.info 后照发），实得 " .. tostring(p2) .. "/" .. tostring(e2))
    check(#zip_calls == 0, "拒绝发布时不得写 zip，实写 " .. #zip_calls)

    -- 1c) 空正文（raw/chapter 都取不到）→ 必须拒绝发布
    zip_calls = {}
    reads.u1, reads.ch2 = "", ""
    reads.ch1 = nil
    package.loaded.download.read_chapter = function() return nil end
    local p3, e3 = Epub.export("B3", CHS, "空书", "作者")
    check(p3 == nil and type(e3) == "string",
        "空正文必须拒绝发布，实得 " .. tostring(p3) .. "/" .. tostring(e3))
    check(#zip_calls == 0, "空正文拒绝发布时不得写 zip，实写 " .. #zip_calls)

    _G.wr = nil
    os.execute("rm -rf /tmp/wr_report_port_assets /tmp/wr_report_port_export")
end

---------------------------------------------------------------- 2) Cookie 32 键上限只限新增

do
    local Cookie = require("cookie")
    local jar = { wr_skey = "oldkey123" }
    for i = 1, 31 do jar["wr_k" .. i] = "v" .. i end  -- 共 32 键，已达上限
    local rotated = Cookie.merge_set_cookie(jar, "wr_skey=newkey456")
    check(rotated.wr_skey == "newkey456",
        "满 32 键时已有 wr_skey 仍必须能轮换（旧代码 count<32 拦掉→被迫重扫）")

    local capped = Cookie.merge_set_cookie(jar, "wr_newkey=brandnew")
    check(capped.wr_newkey == nil, "满 32 键时新增键仍应被拦")

    local below = Cookie.merge_set_cookie({ wr_skey = "old" }, "wr_skey=new")
    check(below.wr_skey == "new", "未满时正常更新")
end

---------------------------------------------------------------- 3) 随机源卫生

do
    local saved_randomseed = math.randomseed
    local seeded = 0
    math.randomseed = function() seeded = seeded + 1 end
    package.loaded.protocol = nil
    local WeRead = require("protocol")
    check(seeded == 0, "protocol 加载期不得调用全局 math.randomseed，实调 " .. seeded)

    local next_nonce = WeRead._next_nonce
    check(type(next_nonce) == "function", "应导出模块内 nonce 生成器（替代全局 math.random）")
    if type(next_nonce) == "function" then
        local a, b = next_nonce(9999), next_nonce(9999)
        check(type(a) == "number" and type(b) == "number" and a >= 0 and a <= 9999 and b >= 0 and b <= 9999,
            "模块内 nonce 应在请求范围内，实得 " .. tostring(a) .. "/" .. tostring(b))
        check(a ~= b, "连续 nonce 不应恒定（旧模块加载播种一次仍可预测，但至少逐次变化）")
    end
    math.randomseed = saved_randomseed
    package.loaded.protocol = nil
end

print("report_port done: " .. (fails == 0 and "ALL PASS" or ("FAILS=" .. fails)))
return fails
