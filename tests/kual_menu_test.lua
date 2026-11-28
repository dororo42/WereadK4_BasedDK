-- kual_menu_test — KUAL 菜单合并的纯函数主机测。
--
-- 为什么值得写：merge 直接改写 KOReader 的 menu.json——写坏它，KOReader 的
-- KUAL 入口整个消失（别人的入口，不可再生）。故障面在：非幂等（重复部署重复
-- 插入）、误删 KOReader 自身条目、坏输入写盘、定义/层级升级后旧位不归位
-- （跨层残留）。全部钉死。
--
-- 契约：suite 返回失败计数（勿 os.exit）。

local fails = 0
local function check(cond, msg)
    if not cond then
        print("FAIL kual_menu: " .. msg)
        fails = fails + 1
    end
end

package.path = "src/lua/lib/?.lua;src/lua/?.lua;" .. package.path
package.loaded.kual_menu = nil
local KualMenu = require("kual_menu")

local function ko_menu()
    return { items = {
        { name = "KOReader", items = {
            { name = "Start KOReader", action = "/mnt/us/koreader/koreader.sh" },
            { name = "Start SSH server", action = "./bin/koreader-ext.sh" },
        } },
        { name = "KUAL", items = { { name = "collate" } } },
    } }
end

-- 1) 归一化合并：app 顶层第 1 位；weread-only 在 KOReader 子菜单第 1 位；
--    KOReader 自身条目原样保留
local menu = ko_menu()
local new_menu, status = KualMenu.merge(menu)
check(status == "merged", "应合并，实得 " .. tostring(status))
local app = new_menu.items[1]
check(app and app.name == "Start WeRead (BasedDK)"
    and app.action == "/mnt/us/weread/start.sh" and app.exitmenu == true
    and app.priority == 0,
    "顶层第 1 位必须是 Start WeRead (BasedDK)（app 项），实得 "
    .. tostring(app and app.name) .. "/" .. tostring(app and app.action))
check(#new_menu.items == 3 and new_menu.items[2].name == "KOReader"
    and new_menu.items[3].name == "KUAL",
    "顶层应为 app + KOReader + KUAL 三项，实得 "
    .. tostring(#new_menu.items) .. " 项（" .. tostring(new_menu.items[2].name) .. "）")
local ko = new_menu.items[2]
local first = ko.items[1]
check(first and first.name == "Start weread only" and first.priority == 1
    and first.action == "/mnt/us/weread/k4weread.sh" and first.params == "start",
    "KOReader 子菜单第 1 位必须是 Start weread only（priority 1），实得 "
    .. tostring(first and first.name) .. "/" .. tostring(first and first.priority))
check(ko.items[2].name == "Start KOReader" and ko.items[3].name == "Start SSH server",
    "KOReader 自身条目必须原样保留，实得 "
    .. tostring(ko.items[2].name) .. "/" .. tostring(ko.items[3].name))

-- 2) 幂等归一化：重复合并无重复、位次不变
new_menu, status = KualMenu.merge(new_menu)
check(status == "merged" and #new_menu.items == 3
    and #new_menu.items[2].items == 3
    and new_menu.items[1].name == "Start WeRead (BasedDK)",
    "重复合并必须幂等（顶层 3 项、子菜单 3 项、app 仍首位），实得 " .. tostring(status))

-- 3) 跨层旧位归一：app 残留在子菜单、weread-only 残留在顶层（迁移中形态）
--    重跑 merge 必须全归位且不重复（真机 11-28 两轮迁移的两种中间形态）
menu = ko_menu()
table.insert(menu.items[1].items, 1, { name = "Start WeRead (BasedDK)",
    action = "/mnt/us/weread/start.sh", exitmenu = true, status = false })
table.insert(menu.items, 1, { name = "Start weread only", priority = 3,
    action = "/mnt/us/weread/k4weread.sh", params = "start", status = false })
new_menu, status = KualMenu.merge(menu)
check(status == "merged" and new_menu.items[1].name == "Start WeRead (BasedDK)",
    "跨层残留必须归位：app 回顶层第 1 位，实得 " .. tostring(new_menu.items[1].name))
check(#new_menu.items == 3, "顶层不得残留重复（3 项），实得 " .. #new_menu.items)
local ko2 = new_menu.items[2]
check(ko2.items[1].name == "Start weread only" and #ko2.items == 3,
    "子菜单 weread-only 归位第 1 位且无残留（3 项），实得 "
    .. tostring(ko2.items[1].name) .. "/" .. tostring(#ko2.items))

-- 4) 无 KOReader 节点：app 照常放顶层，weread-only 跳过并如实报状态
new_menu, status = KualMenu.merge({ items = { { name = "其它", items = {} } } })
check(status == "no-koreader-node" and new_menu.items[1].name == "Start WeRead (BasedDK)",
    "无节点时应放 app 且报 no-koreader-node，实得 "
    .. tostring(status) .. "/" .. tostring(new_menu.items[1].name))
check(#new_menu.items == 2, "无节点时顶层应 2 项（app + 其它），实得 " .. #new_menu.items)

-- 5) 坏输入：拒绝且不崩
new_menu, status = KualMenu.merge(nil)
check(status == "bad-menu", "nil 应判 bad-menu，实得 " .. tostring(status))
new_menu, status = KualMenu.merge({ items = "x" })
check(status == "bad-menu", "items 非表应判 bad-menu，实得 " .. tostring(status))

print("kual_menu done: " .. (fails == 0 and "ALL PASS" or "FAILS=" .. fails)
    .. " (fails=" .. fails .. ")")
return fails
