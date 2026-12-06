-- reader.lua 周期全刷回归：翻页路径是否真的按 N 次绘制发一次 slow（fx=3）。
--
-- 为什么值得写：翻页只发 partial（fx=0）时屏幕照样有字、也不报错，
-- 只有连续翻页后白区逐渐发灰才暴露——主机测试必须钉住"第几次绘制用哪档"。
-- 锚点：fx 档位来自 src/device/fb.h（0 partial 不闪 / 3 slow 闪+清残影），
-- slow 的 no-op 豁免由 K4Refresh 真机验证；这不是把实现重述一遍。
--
-- 契约：suite 返回失败计数（勿 os.exit）。

package.path = "src/lua/lib/?.lua;src/lua/?.lua;tests/?.lua;" .. package.path

local fails = 0
local function check(cond, msg)
    if not cond then
        print("FAIL reader_refresh: " .. msg)
        fails = fails + 1
    end
end

local Config = require("config")
-- 前序 suite（clock/downloaded/epub）会把 package.loaded.log 换成静音桩；本 suite
-- 要验证 slow 行真的落盘，必须拿回真模块，并让 reader 重新绑定到它。
package.loaded.log = nil
local Log = require("log")
Config.PATH = os.tmpname()
local TMP_LOG = os.tmpname()
Log.PATH = TMP_LOG
Log.enabled = true
Log.level = "I"

------------------------------------------------------------------ wr mock
local frame_fx, keys = {}, {}
wr = {
    fb_open = function() return true end,
    fb_close = function() end,
    fb_w = function() return 600 end,
    fb_h = function() return 800 end,
    fb_fill = function() end,
    fb_text = function() end,
    fb_text_ft = function() end,
    fb_image = function() end,
    fb_quant = function() end,
    fb_refresh = function(fx) frame_fx[#frame_fx + 1] = fx end,
    font_load = function() return 1 end,
    font_close = function() end,
    font_width = function(_, s) return #tostring(s) * 13 end,
    input_open = function() return true end,
    input_close = function() end,
    input_poll = function() return table.remove(keys, 1) or "Back" end,
    millis = function() return 0 end,
}

package.loaded.reader = nil
local Reader = require("reader")

------------------------------------------------------------------ 1) 纯函数
local function seq(start, n, every)
    local out = {}
    for i = start, start + n - 1 do
        out[#out + 1] = Reader.refresh_fx(i, every)
    end
    return table.concat(out, ",")
end

-- 首绘 slow，其后每 4 次绘制一次 slow（draw 1/5/9 为 3，其余 0）
check(seq(1, 9, 4) == "3,0,0,0,3,0,0,0,3", "every=4 的档位序列错误：" .. seq(1, 9, 4))
check(seq(1, 6, 2) == "3,0,3,0,3,0", "every=2 的档位序列错误：" .. seq(1, 6, 2))
check(seq(1, 4, 1) == "3,3,3,3", "every=1 应每次 slow")
-- 非法参数收敛：every<1 回退默认 4；draw_no 非法按首绘处理
check(Reader.refresh_fx(1, 0) == Reader.FX_SLOW
    and Reader.refresh_fx(2, 0) == Reader.FX_PARTIAL, "every=0 应回退默认 4")
check(Reader.refresh_fx(nil, nil) == Reader.FX_SLOW, "nil 参数应按首绘 slow")
check(Reader.refresh_fx(-3, 4) == Reader.FX_SLOW, "负数 draw_no 应按首绘 slow")
check(Reader.FX_PARTIAL == 0 and Reader.FX_SLOW == 3, "fx 档位必须与 src/device/fb.h 一致")

------------------------------------------------------------------ 2) 翻页回环
-- 120 段 × 39 字：默认 22pt/1.54 → 21 行/页 → 23 页，足够翻 12 次。
local paras = {}
for i = 1, 120 do paras[i] = ("字"):rep(39) end
local TEXT = table.concat(paras, "\n")

local function read(keys_list)
    frame_fx, keys = {}, keys_list
    return Reader.open(TEXT, "标题", 1)
end

local k12 = {}
for i = 1, 12 do k12[i] = "Down" end
k12[#k12 + 1] = "Back"
local ret = read(k12)

check(#frame_fx == 13, "首绘 + 12 次翻页应 13 次刷新，实得 " .. #frame_fx)
check(ret.page == 13 and ret.action == "exit",
    "应翻到第 13 页后按 Back 退出，实得 page=" .. tostring(ret.page)
        .. " action=" .. tostring(ret.action))
for i = 1, #frame_fx do
    local want = ((i - 1) % 4 == 0) and 3 or 0
    check(frame_fx[i] == want, string.format("第 %d 次绘制 fx 应为 %d，实得 %s",
        i, want, tostring(frame_fx[i])))
end
check(#frame_fx == 13 and frame_fx[1] == 3 and frame_fx[13] == 3,
    "首绘与第 13 次绘制（1+3×4）都应是 slow")

-- 每 4 次绘制一行日志：13 次绘制 → 4 行 slow（draw 1/5/9/13）
local f = io.open(TMP_LOG, "r")
local logged = f and f:read("*a") or ""
if f then f:close() end
local n_log = 0
for _ in logged:gmatch("refresh slow:") do n_log = n_log + 1 end
check(n_log == 4, "app.log 应有 4 行 refresh slow，实得 " .. n_log)

------------------------------------------------------------------ 3) 开章首绘
-- 换章重新 Reader.open：计数器按新会话从头算，首绘必须 slow（整屏换内容先清底）。
local ret2 = read({ "Back" })
check(#frame_fx == 1 and frame_fx[1] == 3,
    "开章首绘应只有一次 slow，实得 " .. table.concat(frame_fx, ","))
check(ret2.action == "exit", "Back 应返回 exit")

if fails == 0 then print("reader_refresh: all checks passed") end
os.remove(TMP_LOG)
os.remove(Config.PATH)
-- 不把本 suite 的真实例留给后续 suite（与 download_assets 的收尾同口径）。
package.loaded.reader = nil
package.loaded.log = nil
return fails
