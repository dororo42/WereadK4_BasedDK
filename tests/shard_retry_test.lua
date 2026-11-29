-- 瞬坏分片重试回归：真机《大地的阶梯》ch9 的 Shard MD5 mismatch。
--
-- 故障链（设备 2026-11-29 09:30 app.log）：整本下载 11 章，ch9 单章报
-- `shard decode: Shard MD5 mismatch`，成功 10 失败 1，汇总屏把用户吓成"有错误"。
-- 取证（同章当下重探）：t_0/t_1 各自 md5=OK、decode_shards 成功解出 76171 字节
-- ⇒ 那次是**瞬时坏响应**（网络层截断/污染），不是会话失效、不是书本身坏。
-- 旧代码只在 EMPTY-SHARD 时续期重试，decode 失败直接判死——瞬时抖一次就永久缺章。
--
-- 契约：suite 返回失败计数（勿 os.exit）；与同进程其它 suite 互不污染。

package.path = "src/lua/lib/?.lua;src/lua/?.lua;tests/?.lua;" .. package.path

for _, name in ipairs({ "api", "auth", "config", "download", "html_text",
                       "reader", "pathsafe", "shard" }) do
    package.loaded[name] = nil
end

local fails = 0
local function check(cond, msg)
    if not cond then
        print("FAIL shard_retry: " .. msg)
        fails = fails + 1
    end
end

local Config = require("config")
local saved_config_path = Config.PATH
Config.PATH = "/tmp/wr_shard_retry_config.json"
local Api = require("api")
local saved_auth_path = Api.AUTH_PATH
Api.AUTH_PATH = "/tmp/wr_shard_retry_auth.json"

-- 合法 shard：32 位大写 MD5(body) + body；body 首字节是格式标记，其后 base64。
-- 只要 md5 对齐，decode_shards 就能解出 "PAYLOAD"（空换位表时 reverse_swaps 不动）。
local Crypto = require("crypto")
local Shard = require("shard")
local function good_shard()
    local body = "X" .. "UEFZTE9BRA=="     -- base64("PAYLOAD")
    return Crypto.md5_hex(body):upper() .. body
end
local EXPECTED = Shard.decode_shards(good_shard())  -- decoder 自身口径（含换位）
local function bad_shard(good)
    local first = good:sub(1, 1)
    return ((first == "0") and "1" or "0") .. good:sub(2)  -- 保证 md5 前缀必变
end

do
    package.loaded.download = nil
    local Download = require("download")
    Download.SPOOL = "/tmp/wr_shard_retry_books"   -- epub 路径会 save_raw，隔离到 tmp
    local Shard = require("shard")
    local good = good_shard()

    -- 1) 瞬时坏响应：t_0 第一次坏、第二次好 → 应重试成功，且不得触发续期。
    local Auth = require("auth")
    local saved_renew = Auth.renew
    local renew_called = false
    Auth.renew = function() renew_called = true; return "replaced" end
    local t0_calls = 0
    wr = {
        http_req = function(opts)
            local u = tostring(opts.url)
            if u:find("e_0", 1, true) then return '{"bookId":"b1"}', 200 end
            if u:find("t_0", 1, true) then
                t0_calls = t0_calls + 1
                return (t0_calls == 1) and bad_shard(good) or good, 200
            end
            if u:find("t_1", 1, true) then return nil, 500 end
            return nil, 500
        end,
    }
    local text, err = Download.fetch_chapter_text("b1", "u1", "psvts")
    check(text == EXPECTED, "瞬时坏分片重试后应拿到正文，实得 " .. tostring(err))
    check(t0_calls == 2, "应恰好重试一次 t_0，实发 " .. t0_calls .. " 次")
    check(not renew_called, "decode 失败不是会话失效，不该误触续期（扫码风控）")

    -- 2) 持续坏响应：两次都坏 → 仍要如实失败，不能假绿。
    t0_calls = 0
    wr = {
        http_req = function(opts)
            local u = tostring(opts.url)
            if u:find("e_0", 1, true) then return '{"bookId":"b1"}', 200 end
            if u:find("t_0", 1, true) then t0_calls = t0_calls + 1; return bad_shard(good), 200 end
            if u:find("t_1", 1, true) then return nil, 500 end
            return nil, 500
        end,
    }
    local bad_text, bad_err = Download.fetch_chapter_text("b1", "u1", "psvts")
    check(bad_text == nil and type(bad_err) == "string",
        "持续坏分片必须如实失败，实得 " .. tostring(bad_text) .. " / " .. tostring(bad_err))
    check(t0_calls == 2, "持续坏也只重试一次（不打成心跳），实发 " .. t0_calls .. " 次")

    -- 3) epub 路径（e_0 分片）同样要能扛瞬时坏响应。
    local e0_calls = 0
    wr = {
        http_req = function(opts)
            local u = tostring(opts.url)
            if u:find("e_0", 1, true) then
                e0_calls = e0_calls + 1
                return (e0_calls == 1) and bad_shard(good) or good, 200
            end
            if u:find("e_1", 1, true) or u:find("e_3", 1, true) then return nil, 500 end
            if u:find("t_0", 1, true) then return good, 200 end
            return nil, 500
        end,
    }
    local epub_text, epub_err = Download.fetch_chapter_text("b1", "u2", "psvts")
    check(epub_text == EXPECTED, "epub 路径瞬时坏分片也应重试成功，实得 " .. tostring(epub_err))
    check(e0_calls == 2, "epub 路径应恰好重试一次 e_0，实发 " .. e0_calls .. " 次")

    Auth.renew = saved_renew
    _G.wr = nil
end

Config.PATH = saved_config_path
Api.AUTH_PATH = saved_auth_path
os.remove("/tmp/wr_shard_retry_config.json")
os.execute("rm -rf /tmp/wr_shard_retry_books")
print("shard_retry done: " .. (fails == 0 and "ALL PASS" or ("FAILS=" .. fails)))
return fails
