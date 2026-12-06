-- tests/error_codes_test.lua — 按书致命码分类（移植 weread/lib/error_codes.lua，
-- 但错误码来源必须同时认本仓的 errCode= 与插件/新接口的 error_code=）。
--
-- 要害：-2012/-2013 是会话类，绝不能进致命集合——把它们判成「这本书坏了」会让
-- 一次登录抖动永久跳过可读的书。真机 app.log 目前只取样到 -2012，其余致命码
-- 沿用插件 v9.15 的集合，见文件末尾的取样说明。
package.path = "src/lua/lib/?.lua;src/lua/?.lua;" .. package.path

local ErrorCodes = require("error_codes")

local fails = 0
local function check(cond, msg)
    if not cond then
        fails = fails + 1
        print("  FAIL error_codes: " .. msg)
    end
end

-- 1) 表形态：本仓 gateway 字段是 errCode；插件/章节接口可能出现 error_code
check(ErrorCodes.extract({ errCode = -2003 }) == "-2003", "errCode 表字段")
check(ErrorCodes.extract({ error_code = "-2008" }) == "-2008", "error_code 表字段")
check(ErrorCodes.extract({ errcode = -2030 }) == "-2030", "errcode 小写表字段")
check(ErrorCodes.extract({ code = -2040 }) == nil, "不认识的字段不得猜")

-- 2) 字符串形态：本仓现有错误串 t_0 json: errCode=-2003；插件 v9.13+ 的
--    content.lua 会拼 ", error_code=-2003"。两种都要能认。
check(ErrorCodes.extract("t_0 json: errCode=-2003") == "-2003", "errCode= 串")
check(ErrorCodes.extract("t_0 failed: HTTP 403, error_code=-2008") == "-2008", "error_code= 串")
check(ErrorCodes.extract("errCode:-2030") == "-2030", "冒号分隔也应认")
check(ErrorCodes.extract("-2040") == "-2040", "裸数字串")
check(ErrorCodes.extract("t_0 failed: timeout") == nil, "无码不得猜")

-- 3) 致命集合：与插件 v9.15 FATAL_CODES 一致
for _, code in ipairs({ "-2003", "-2008", "-2030", "-2040" }) do
    check(ErrorCodes.is_fatal(code), code .. " 应判致命")
end
check(ErrorCodes.fatal_code("t_0 json: errCode=-2003") == "-2003", "fatal_code 便于调用方取码")

-- 4) 会话码明确排除：它们属于 Auth 的二次确认，不属于按书终止
for _, code in ipairs({ "-2012", "-2013" }) do
    check(ErrorCodes.is_fatal(code) == false, code .. " 是会话码，不得判致命")
    check(ErrorCodes.is_auth(code), code .. " 应判会话码")
end

-- 5) 其它值：0/未知/空/nil 一律不致命
check(ErrorCodes.is_fatal("0") == false, "0 不是错误")
check(ErrorCodes.is_fatal(-2022) == false, "未列入的码不得判致命（-2022 是参数拒绝）")
check(ErrorCodes.is_fatal(nil) == false, "nil 不得判致命")
check(ErrorCodes.is_fatal("") == false, "空串不得判致命")

-- 6) 即使调用方把会话码塞进 fatal 表，is_fatal 仍要挡掉（防御性双保险）
local saved = ErrorCodes.FATAL_CODES["-2012"]
ErrorCodes.FATAL_CODES["-2012"] = true
check(ErrorCodes.is_fatal("-2012") == false, "FATAL_CODES 被污染时也不得把会话码判致命")
ErrorCodes.FATAL_CODES["-2012"] = saved

print("error_codes: " .. fails .. " failure(s)")
return fails
