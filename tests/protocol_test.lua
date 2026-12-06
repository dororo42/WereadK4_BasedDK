-- protocol.normalize_cover_url：封面 CDN 分辨率 token 升级。
-- 参照实现 weread_K4.koplugin weread/lib/protocol.lua:297-302（v9.15, d853bd1）：
--   url:gsub("/t%d+_", "/t9_"):gsub("/s_", "/t9_")
-- 本仓此前只做了 /t%d+_ 一条，书架返回的 /s_ 缩略图会一直保持低清。
local WeRead = require("protocol")

local fails = 0
local function check(cond, msg)
    if not cond then
        fails = fails + 1
        print("FAIL protocol: " .. msg)
    end
end

local function eq(got, want, msg)
    check(got == want, msg .. "，期望 " .. tostring(want) .. " 实得 " .. tostring(got))
end

-- 1) /s_ 缩略图 → t9_
eq(WeRead.normalize_cover_url("https://wfqqreader-1252317822.image.myqcloud.com/cover/1/2/s_1.jpg"),
   "https://wfqqreader-1252317822.image.myqcloud.com/cover/1/2/t9_1.jpg",
   "/s_ 应升级为 /t9_")

-- 2) 已是数字 token：原样进 t9_（保持既有行为）
eq(WeRead.normalize_cover_url("https://x/cover/1/t1_2.jpg"), "https://x/cover/1/t9_2.jpg", "t1_ → t9_")
eq(WeRead.normalize_cover_url("https://x/cover/1/t9_2.jpg"), "https://x/cover/1/t9_2.jpg", "t9_ 不重复改")
eq(WeRead.normalize_cover_url("https://x/t12_9.jpg"), "https://x/t9_9.jpg", "多位数字 token → t9_")

-- 3) 多个 token 全部替换（与参照实现的 gsub 语义一致）
eq(WeRead.normalize_cover_url("https://x/s_a/t3_b"), "https://x/t9_a/t9_b", "多处 token 都替换")

-- 4) 不误伤：没有 token 的 URL、非字符串、空串原样返回
eq(WeRead.normalize_cover_url("https://x/cover/1.jpg"), "https://x/cover/1.jpg", "无 token 不变")
eq(WeRead.normalize_cover_url("/s_foo"), "/t9_foo", "相对路径同样替换")
check(WeRead.normalize_cover_url(nil) == nil, "nil 原样返回")
check(WeRead.normalize_cover_url("") == "", "空串原样返回")
local t = { "x" }
check(WeRead.normalize_cover_url(t) == t, "非字符串原样返回")

print("protocol: " .. fails .. " failure(s)")
return fails
