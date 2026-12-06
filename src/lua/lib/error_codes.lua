-- error_codes.lua — 服务端业务错误码分类（按书致命 vs 会话失效）。
--
-- 语义移植自 weread_K4.koplugin weread/lib/error_codes.lua（v9.15, f1d41b6），
-- 但本仓的错误串先于插件 token 落地：既有 `errCode=`（download/report/sync），
-- 插件 v9.13+ 的 content.lua 则拼 `error_code=`——两个来源都要认。
--
-- 纪律：只有 FATAL_CODES 里的码才允许终止整本书的批量下载/上报。-2012/-2013
-- 是会话类（Auth 二次确认的职责），即使误入 FATAL_CODES 也必须被挡掉：判错
-- 一次会话抖动就会让一本原本可读的书被永久跳过。

local ErrorCodes = {}

-- 插件 v9.15 error_codes.lua:5-7 同集合（服务端拒绝这本书，不是网络/会话问题）
ErrorCodes.FATAL_CODES = {
    ["-2003"] = true,
    ["-2008"] = true,
    ["-2030"] = true,
    ["-2040"] = true,
}

-- 会话类：report.lua / Auth 的失败自愈判据
ErrorCodes.AUTH_CODES = {
    ["-2012"] = true,
    ["-2013"] = true,
}

local function normalize(code)
    if type(code) == "number" then
        if code ~= code then return nil end             -- NaN
        return string.format("%d", code)
    end
    if type(code) ~= "string" then return nil end
    local s = code:match("^%s*(-?%d+)%s*$")
    return s
end
ErrorCodes.normalize = normalize

-- extract(value) -> code string | nil
--   value 可以是：JSON 解出来的表（errCode/errcode/error_code）、
--   本仓错误串（`t_0 json: errCode=-2003`）、插件 token（`error_code=-2008`）、
--   或裸码（`"-2040"`）。
function ErrorCodes.extract(value)
    if type(value) == "table" then
        return normalize(value.errCode or value.errcode
            or value.error_code or value.errorCode)
    end
    if type(value) == "number" then return normalize(value) end
    if type(value) ~= "string" then return nil end
    local code = value:match("error_code%s*[=:]%s*(-?%d+)")
        or value:match("errCode%s*[=:]%s*(-?%d+)")
        or value:match("errcode%s*[=:]%s*(-?%d+)")
        or value:match("^%s*(-?%d+)%s*$")
    return code
end

function ErrorCodes.is_auth(code)
    local c = normalize(code) or ErrorCodes.extract(code)
    return c ~= nil and ErrorCodes.AUTH_CODES[c] == true
end

function ErrorCodes.is_fatal(code)
    local c = normalize(code) or ErrorCodes.extract(code)
    if c == nil then return false end
    if ErrorCodes.AUTH_CODES[c] then return false end   -- 会话问题永远不是按书致命
    return ErrorCodes.FATAL_CODES[c] == true
end

-- 便捷入口：从任意错误值取「致命码」，非致命返回 nil。
function ErrorCodes.fatal_code(value)
    local c = normalize(value) or ErrorCodes.extract(value)
    return (c ~= nil and ErrorCodes.is_fatal(c)) and c or nil
end

return ErrorCodes
