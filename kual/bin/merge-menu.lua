-- merge-menu.lua — 设备端执行：weread-dyn /mnt/us/weread/merge-menu.lua
-- 把微信读书启动项幂等并入 /mnt/us/extensions/koreader/menu.json 的 KOReader
-- 子菜单（顶层 k4weread / weread 独立入口已由 deploy-kual.sh 删除）。合并逻辑
-- 在 lib/kual_menu.lua（纯函数、主机可测），这里只做设备 IO。
package.path = "/mnt/us/weread/lua/lib/?.lua;" .. package.path

local Json = require("json")
local KualMenu = require("kual_menu")

local PATH = "/mnt/us/extensions/koreader/menu.json"
local f = io.open(PATH, "r")
if not f then
    print("KUAL-MERGE no-koreader-menu")
    return
end
local text = f:read("*a")
f:close()

local menu = Json.decode(text or "")
local new_menu, status = KualMenu.merge(menu)
if status == "merged" then
    Json.write_atomic(PATH, new_menu)
end
print("KUAL-MERGE " .. status)
