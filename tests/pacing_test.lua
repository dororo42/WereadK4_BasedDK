-- tests/pacing_test.lua — 请求冷却（原生适配版：只做冷却，不做 inline sleep）。
--
-- 插件 v9.15 的 pacing.lua 同时做同类请求间隙+抖动+阶梯冷却；本仓是单进程同步 UI，
-- 任何 sleep 都会卡翻页。因此这里只保留「响应限流后按 scope 冷却」这一半：
-- 冷却期内不发请求，直接返回 pacing_wait:<秒>:<scope>，由调用方决定放弃/提示。
package.path = "src/lua/lib/?.lua;src/lua/?.lua;" .. package.path

local Pacing = require("pacing")
local Api = require("api")

local fails = 0
local function check(cond, msg)
    if not cond then
        fails = fails + 1
        print("  FAIL pacing: " .. msg)
    end
end

local saved_now = Pacing._now
local now = 1000
Pacing._now = function() return now end
Pacing.reset_all()

local REPORT = "https://weread.qq.com/web/book/read"
local CONTENT = "https://weread.qq.com/web/book/chapter/t_0"
local GATEWAY = "https://i.weread.qq.com/api/agent/gateway"
local LOGIN = "https://weread.qq.com/web/login/renewal"
local ASSET = "https://res.weread.qq.com/wrco/tar_CB_1_1"

-- 1) URL → scope
check(Pacing.scope_of(REPORT) == "report", "report scope")
check(Pacing.scope_of(CONTENT) == "content", "content scope")
check(Pacing.scope_of(GATEWAY) == "gateway", "gateway scope")
check(Pacing.scope_of(LOGIN) == "login", "login scope")
check(Pacing.scope_of(ASSET) == "asset", "asset scope")
check(Pacing.scope_of("https://example.com/x") == "other", "unknown scope")

-- 2) 初始放行
local s, w = Pacing.gate(REPORT)
check(s == "report" and w == nil, "无冷却时 gate 应放行")

-- 3) 429 → 15s，同一 scope 的其它 URL 也挡住
Pacing.note(REPORT, 429, "")
s, w, _ = Pacing.gate(REPORT)
check(s == nil and w == 15, "429 后应冷却 15s，实得 " .. tostring(w))
check(Pacing.remaining("report") == 15, "remaining 应报 15s")
local s2, w2 = Pacing.gate("https://weread.qq.com/web/book/read?x=1")
check(s2 == nil and w2 == 15, "同 scope 不同 URL 共用冷却")

-- 4) scope 隔离：report 冷却不影响 gateway
local gs, gw = Pacing.gate(GATEWAY)
check(gs == "gateway" and gw == nil, "不同 scope 不得互相阻塞")

-- 5) 时间走到期后放行
now = 1015
s, w = Pacing.gate(REPORT)
check(s == "report" and w == nil, "冷却到期后应放行，实得 " .. tostring(w))

-- 6) 连续限流阶梯 15→30→60→90→300，封顶 300
Pacing.reset_all()
now = 2000
Pacing.note(REPORT, 429, "")
check(Pacing.remaining("report") == 15, "第 1 次 15s")
Pacing.note(REPORT, 429, "")
check(Pacing.remaining("report") == 30, "第 2 次 30s")
Pacing.note(REPORT, 429, "")
check(Pacing.remaining("report") == 60, "第 3 次 60s")
Pacing.note(REPORT, 429, "")
check(Pacing.remaining("report") == 90, "第 4 次 90s")
for _ = 1, 6 do Pacing.note(REPORT, 429, "") end
check(Pacing.remaining("report") == 300, "阶梯应封顶 300s，实得 " .. tostring(Pacing.remaining("report")))

-- 7) 成功响应清零
Pacing.note(REPORT, 200, '{"succ":true}')
check(Pacing.remaining("report") == 0, "2xx 必须解除冷却")
check(Pacing.gate(REPORT) == "report", "解除后应放行")

-- 8) 限流 body 只在 4xx 时采信：正文/成功响应里出现同样字样不得误判
Pacing.reset_all()
Pacing.note(CONTENT, 400, "操作过于频繁，请稍后再试")
check(Pacing.remaining("content") == 15, "4xx + 限流文案应触发冷却")
Pacing.reset_all()
Pacing.note(CONTENT, 500, "操作过于频繁")
check(Pacing.remaining("content") == 0, "5xx 不按限流处理（服务端故障不是风控）")
Pacing.reset_all()
Pacing.note(CONTENT, 200, "书里恰好写了“操作过于频繁”")
check(Pacing.remaining("content") == 0, "200 正文不得触发限流")
Pacing.note(CONTENT, 499, "")
check(Pacing.remaining("content") == 15, "499 同 429")

-- 9) 错误串格式：调用方按这个前缀识别，不要改
check(Pacing.wait_error(15, "report") == "pacing_wait:15:report",
    "冷却错误串必须是 pacing_wait:<秒>:<scope>")

-- 10) max_remaining：批量下载在每章前取多 scope 的最大等待
Pacing.reset_all()
now = 3000
Pacing.note(REPORT, 429, "")
now = 3005
Pacing.note(CONTENT, 429, "")
local mr, ms = Pacing.max_remaining({ "report", "content" })
check(mr == 15 and ms == "content",
    "max_remaining 应取最大剩余并给出 scope，实得 " .. tostring(mr) .. "/" .. tostring(ms))

-- 11) Api.http_req：冷却期内不发请求，直接回 pacing_wait；成功请求解除冷却
Pacing.reset_all()
now = 4000
Pacing.note(REPORT, 429, "")
local saved_wr = _G.wr
local called = 0
_G.wr = { http_req = function() called = called + 1; error("冷却期内不得触网") end }
local body, err = Api.http_req({ url = REPORT })
check(body == nil and err == "pacing_wait:15:report",
    "Api.http_req 冷却期应直接回 pacing_wait，实得 " .. tostring(err))
check(called == 0, "冷却期内不得调用 wr.http_req")

Pacing.reset_all()
_G.wr = { http_req = function(opts)
    called = called + 1
    check(opts.url == REPORT, "透传 URL")
    return '{"succ":true}', 200, { ["set-cookie"] = "" }
end }
body, err = Api.http_req({ url = REPORT })
check(body == '{"succ":true}' and err == 200, "放行时应透传 body/status")
check(called == 1, "放行时应调用一次 wr.http_req")

-- 12) 手动探测 no_pacing 绕过冷却，但不得因该请求成功而清除冷却
Pacing.reset_all()
now = 5000
Pacing.note(REPORT, 429, "")
_G.wr = { http_req = function() return "{}", 200, {} end }
local b2, st2 = Api.http_req({ url = REPORT, no_pacing = true })
check(b2 == "{}" and st2 == 200, "no_pacing 应绕过冷却")
check(Pacing.remaining("report") > 0, "绕过请求不得顺手清除冷却")

-- 还原，避免污染后续 suite
_G.wr = saved_wr
Pacing._now = saved_now
Pacing.reset_all()

print("pacing: " .. fails .. " failure(s)")
return fails
