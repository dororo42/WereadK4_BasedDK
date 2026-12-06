-- pacing.lua — 请求级冷却（原生适配版）。
--
-- 语义取自 weread_K4.koplugin weread/lib/pacing.lua（v9.15, d59fcdc），但刻意只
-- 保留一半：插件同时做同类请求间隙 + 抖动 + 429 阶梯冷却；本仓是单进程同步 UI，
-- 任何 sleep 都会直接卡住翻页/按键。这里**只在收到限流信号后按 scope 冷却**：
--   · 冷却期内 Api.http_req 不发请求，直接回 "pacing_wait:<秒>:<scope>"；
--   · 2xx 清零；429/499 或 4xx + 限流文案按 15/30/60/90/300s 阶梯；
--   · 网络失败（status 是错误串）不判限流，也不清零已确认的冷却。
-- 调用方（批量下载/菜单）负责提示剩余秒数并停手，绝不在这里等待。

local Pacing = {}

Pacing.LEVELS = { 15, 30, 60, 90, 300 }
Pacing.BLOCKED_PREFIX = "pacing_wait:"

-- 测试可注入时钟（生产环境就是 os.time，秒级足够）
Pacing._now = os.time

local cooldowns = {}          -- scope -> { until_ts=, strikes=, last_status= }
Pacing._cooldowns = cooldowns -- 测试可清空/检查

local ASSET_HOSTS = {
    "res.weread.qq.com",
    "tencent-cloud.com",
    "mmbiz.qpic.cn",
    "mmbiz.qlogo.cn",
}

function Pacing.scope_of(url)
    local u = tostring(url or "")
    if u:find("/web/book/read", 1, true) then return "report" end
    if u:find("/api/agent/gateway", 1, true) then return "gateway" end
    if u:find("/web/book/chapter", 1, true)
        or u:find("/web/reader/", 1, true) then
        return "content"
    end
    if u:find("/api/auth/", 1, true)
        or u:find("/api/userInfo", 1, true)
        or u:find("/api/skills/", 1, true)
        or u:find("/r/weread-skills", 1, true)
        or u:find("/web/login/renewal", 1, true)
        or u:find("/web/confirm", 1, true) then
        return "login"
    end
    for _, host in ipairs(ASSET_HOSTS) do
        if u:find(host, 1, true) then return "asset" end
    end
    return "other"
end

local function rate_limited(status, body)
    local code = tonumber(status)
    if code == 429 or code == 499 then return true end
    if not (code and code >= 400 and code < 500) then return false end
    if type(body) ~= "string" or body == "" then return false end
    local head = body:sub(1, 4096):lower()
    local phrases = {
        "too many requests", "rate limit", "操作过于频繁", "请求过于频繁",
        "访问频繁", "请稍后再试", "风控",
    }
    for _, p in ipairs(phrases) do
        if head:find(p, 1, true) then return true end
    end
    return false
end
Pacing.rate_limited = rate_limited

function Pacing.remaining(scope)
    local entry = cooldowns[scope]
    if not entry then return 0 end
    local left = entry.until_ts - Pacing._now()
    return left > 0 and left or 0
end

-- 放行：返回 scope；冷却中：返回 nil, 剩余秒数, scope
function Pacing.gate(url)
    local scope = Pacing.scope_of(url)
    local left = Pacing.remaining(scope)
    if left > 0 then return nil, left, scope end
    return scope
end

function Pacing.note(url, status, body)
    local scope = Pacing.scope_of(url)
    local code = tonumber(status)
    if rate_limited(code, body) then
        local entry = cooldowns[scope] or { strikes = 0 }
        entry.strikes = math.min(#Pacing.LEVELS, (entry.strikes or 0) + 1)
        local seconds = Pacing.LEVELS[entry.strikes]
        entry.until_ts = Pacing._now() + seconds
        entry.last_status = code
        cooldowns[scope] = entry
        return seconds, scope
    end
    -- 只有成功响应解除冷却：一次 404/网络错误不能证明风控已解除。
    if code and code >= 200 and code < 300 then
        cooldowns[scope] = nil
    end
    return nil
end

function Pacing.wait_error(seconds, scope)
    return Pacing.BLOCKED_PREFIX .. tostring(math.floor(tonumber(seconds) or 0))
        .. ":" .. tostring(scope or "unknown")
end

function Pacing.max_remaining(scopes)
    local max, which = 0, nil
    for _, scope in ipairs(scopes or {}) do
        local left = Pacing.remaining(scope)
        if left > max then max, which = left, scope end
    end
    return max, which
end

function Pacing.reset_all()
    for k in pairs(cooldowns) do cooldowns[k] = nil end
end

return Pacing
