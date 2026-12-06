-- tests/renew_test.lua — 续期四态分类器（纯逻辑，主机可跑）。
-- 要害：只有真 expired 才可能要求重扫二维码；network/stale 必须保住现有凭据。
package.path = "src/lua/?.lua;" .. package.path

-- auth.lua 顶层 require 这些模块；主机上没有 wr.* C 绑定，但分类器不碰 wr，
-- 只要加载期不触发即可。protocol/api 在加载期只定义函数与播种 random。
local Auth = require("auth")

local fails = 0
local function check(cond, name, detail)
    if not cond then
        fails = fails + 1
        print("  FAIL " .. name .. (detail and ("  -- " .. tostring(detail)) or ""))
    end
end

local MIN = Auth.RENEW_MIN_SKEY_LEN
local long_key = string.rep("k", MIN)
local short_key = string.rep("k", MIN - 1)

-- 1) 传输层失败 → network（凭据未知，不许动）
check(Auth.classify_renewal({ reached = false }) == "network", "transport failure is network")
check(Auth.classify_renewal({ reached = false, http_status = 500 }) == "network",
    "transport failure outranks any status")

-- 2) 401/403 → expired（服务端直接拒绝凭据，唯一合理的重扫场景）
check(Auth.classify_renewal({ reached = true, http_status = 401 }) == "expired", "401 is expired")
check(Auth.classify_renewal({ reached = true, http_status = 403,
    new_skey = long_key }) == "expired", "403 is expired even with a key")

-- 3) succ=1 + 可用 skey → replaced
check(Auth.classify_renewal({ reached = true, http_status = 200, succ = true,
    new_skey = long_key }) == "replaced", "succ + usable key is replaced")

-- 4) succ=1 + 短/缺 skey → expired（插件在 K5 真机踩到的假阳性：UI 报已续期而会话已死）
check(Auth.classify_renewal({ reached = true, http_status = 200, succ = true,
    new_skey = short_key }) == "expired", "succ + stub skey must NOT report replaced")
check(Auth.classify_renewal({ reached = true, http_status = 200, succ = true }) == "expired",
    "succ + no skey must NOT report replaced")

-- 5) 非成功但有可用替换 key → stale（收下、退避、不重扫）
check(Auth.classify_renewal({ reached = true, http_status = 200, succ = false,
    new_skey = long_key }) == "stale", "usable replacement key is stale")

-- 6) 非成功且无 key → expired
check(Auth.classify_renewal({ reached = true, http_status = 200, succ = false }) == "expired",
    "rejection without key is expired")
check(Auth.classify_renewal({ reached = true, http_status = 500, succ = false,
    new_skey = short_key }) == "expired", "server error without key is expired")

-- 7) 边界：恰好 MIN 长度算可用（差一字节就把好会话判死会白白烧掉一次扫码）
check(#long_key == MIN, "fixture is exactly MIN long")
check(Auth.classify_renewal({ reached = true, http_status = 200, succ = true,
    new_skey = long_key }) == "replaced", "MIN-length key accepted")
check(#short_key == MIN - 1, "short fixture is MIN-1")

-- 7b) 门槛同源性：续期可用判定与 has_login_cookie 必须同一把尺子。
-- 真机 wr_skey 是 8 字符；若这里比 has_login_cookie 严，健康的续期会被判 expired，
-- 白烧掉一次成功续期（插件用 16，本机实测会全线误报）。
local Cookie = require("cookie")
check(Cookie.has_login_cookie({ wr_skey = long_key }),
    "RENEW_MIN_SKEY_LEN key also satisfies has_login_cookie")
check(Cookie.has_login_cookie({ wr_skey = short_key }) == false
      or Auth.classify_renewal({ reached = true, http_status = 200, succ = true,
                                 new_skey = short_key }) ~= "replaced",
    "the two thresholds never disagree in the direction that discards a live session")

-- 8) 幂等：同一响应重复分类结果一致（调用方会重试，分类器不能有记忆）
local r = { reached = true, http_status = 200, succ = true, new_skey = long_key }
check(Auth.classify_renewal(r) == Auth.classify_renewal(r), "classifier is pure")

-- 9) 冷却常量存在且合理（扫码有风控风险，续期不能打成心跳）
check(type(Auth.RENEW_COOLDOWN_S) == "number" and Auth.RENEW_COOLDOWN_S >= 300,
    "renewal cooldown is at least 5 minutes")

-- 10) Auth.status 语义（主菜单状态行数据源，不触网）
package.loaded.api = package.loaded.api or require("api")
local Api = require("api")
local saved_has_login = Api.has_login
Auth.last_renew_result = nil
Api.has_login = function() return false end
check(Auth.status() == "未登录", "无登录态必须显示未登录，实得 " .. Auth.status())
Api.has_login = function() return true end
check(Auth.status() == "已登录", "登录但未检测显示已登录，实得 " .. Auth.status())
Auth.last_renew_result = "replaced"
check(Auth.status() == "在线", "replaced 应显示在线，实得 " .. Auth.status())
Auth.last_renew_result = "stale"
check(Auth.status() == "在线", "stale 也算在线（凭据稍受限）")
Auth.last_renew_result = "expired"
check(Auth.status() == "离线·登录失效", "expired 显示离线·登录失效")
Auth.last_renew_result = "network"
check(Auth.status() == "离线·无网络", "network 显示离线·无网络")
Api.has_login = saved_has_login
Auth.last_renew_result = nil

-- 11) Auth.logout：auth.json 改名保留（.bak-logout-<ts>，误退可恢复），退出后必须
--     判为未登录（成功判据是事后状态，不是 os.execute 返回值——5.1/LuaJIT 口径不一）。
local saved_auth_path = Api.AUTH_PATH
local TDIR = "/tmp/wr_renew_logout_test_" .. tostring(os.time())
os.execute("mkdir -p '" .. TDIR .. "'")
local f = io.open(TDIR .. "/auth.json", "w")
f:write('{"cookies":{"wr_skey":"kkkkkkkk"},"api_key":"testkey","account":{"name":"t"}}')
f:close()
Api.AUTH_PATH = TDIR .. "/auth.json"
check(Api.has_login(), "fixture 必须先判为已登录（否则 logout 测的是空文件）")
local ok1 = Auth.logout()
check(ok1 == true, "退出应返回 true")
check(not Api.has_login(), "退出后必须判为未登录")
local p = io.popen("ls '" .. TDIR .. "'")
local listing = p and p:read("*a") or ""
if p then p:close() end
check(listing:find("auth%.json%.bak%-logout%-%d+", 1, false) ~= nil,
    "原凭据必须改名保留为 .bak-logout-<ts>，实得 " .. listing:gsub("\n", " "))
local ok2 = Auth.logout()
check(ok2 == true, "重复退出应幂等返回 true（文件已不在=已是未登录）")
check(not Api.has_login(), "重复退出后仍是未登录")
Api.AUTH_PATH = saved_auth_path
os.execute("rm -rf '" .. TDIR .. "'")

-- 12) 二次确认状态机（插件 7a99b73 语义）：一次 expired 只记疑点，不把 UI 翻成
--     「扫码重新登录」；连续第二次才 latch。network 不计入认证失败并清零计数。
--     手动检查（force）是用户显式动作，第一次就必须给确定结论。
--     这里只测状态机，不触网（renew 的真实分支由真机 smoke 覆盖）。
local function reset_strikes()
    Auth.last_renew_result = nil
    Auth.auth_strikes = 0
end
-- 状态行同时看登录态：logout 用例已把 fixture 移走，这里只需验状态标签，
-- 不重复造凭据。
local saved_has_login2 = Api.has_login
Api.has_login = function() return true end
reset_strikes()
check(Auth.note_renew_result("expired", false) == nil,
    "第一次 expired 不得 latch")
check(Auth.auth_strikes == 1, "第一次 expired 应记 1 次疑点，实得 " .. tostring(Auth.auth_strikes))
check(Auth.status() == "已登录", "单次疑点不应让主菜单显示登录失效，实得 " .. Auth.status())
Auth.note_renew_result("expired", false)
check(Auth.last_renew_result == "expired" and Auth.auth_strikes == 2,
    "连续第二次 expired 必须 latch，实得 " .. tostring(Auth.last_renew_result))
check(Auth.status() == "离线·登录失效", "确认后状态行必须提示登录失效")

reset_strikes()
Auth.note_renew_result("expired", false)
Auth.note_renew_result("network", false)
check(Auth.auth_strikes == 0, "network 不得计入认证失败，且应清零计数")
check(Auth.last_renew_result == "network", "无网络应显示无网络而不是登录失效")
Auth.note_renew_result("expired", false)
check(Auth.last_renew_result == nil,
    "网络失败后的下一次 expired 仍只是第一次疑点，不得直接 latch")
Auth.note_renew_result("replaced", false)
check(Auth.auth_strikes == 0 and Auth.last_renew_result == "replaced",
    "续期成功必须清零疑点")

reset_strikes()
Auth.note_renew_result("expired", true)
check(Auth.last_renew_result == "expired" and Auth.auth_strikes >= 2,
    "手动检查（force）第一次 expired 就应给确定结论")

reset_strikes()
Auth.note_renew_result("expired", false)
Auth.note_renew_result("expired", false)
Auth.note_renew_result("network", false)
check(Auth.last_renew_result == "expired",
    "已确认的登录失效不应被一次网络失败抹掉（网络恢复后仍要提示重扫）")

-- 13) 续期日志细节：没有区分「无 Set-Cookie」和「短 skey」时，真机只能看到
--     expired 一个词，无法判断是服务端拒绝还是响应形状变了（插件 7a99b73 同因）。
check(Auth.skey_detail({}, false) == "no set-cookie",
    "无 Set-Cookie 必须能单独判出，实得 " .. tostring(Auth.skey_detail({}, false)))
check(Auth.skey_detail({}, true) == "set-cookie without wr_skey",
    "有 Set-Cookie 但无 wr_skey 必须能单独判出，实得 "
        .. tostring(Auth.skey_detail({}, true)))
check(Auth.skey_detail({ wr_skey = short_key }, true):find("short", 1, true) ~= nil,
    "短 skey 必须标注长度不足，实得 " .. tostring(Auth.skey_detail({ wr_skey = short_key }, true)))
check(Auth.skey_detail({ wr_skey = long_key }, true) == "wr_skey len=" .. MIN,
    "可用 skey 只记长度，不泄露内容，实得 " .. tostring(Auth.skey_detail({ wr_skey = long_key }, true)))

reset_strikes()
Api.has_login = saved_has_login2

print("renew_test: " .. fails .. " failure(s)")
return fails
