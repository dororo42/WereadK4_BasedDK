-- kual_menu_test — KUAL 菜单合并的纯函数主机测。
--
-- 为什么值得写：merge 直接改写 KOReader 的 menu.json——写坏它，KOReader 的
-- KUAL 入口整个消失（别人的入口，不可再生）。故障面在：非幂等（重复部署重复
-- 插入）、误删 KOReader 自身条目、坏输入写盘、定义升级后旧位不归位。全部钉死。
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

-- 1) 归一化合并：weread-only 第 1 位（priority 1）+ 本仓 app 第 2 位，
--    KOReader 自身条目原样保留在后面
local function ko_menu()
    return { items = {
        { name = "KOReader", items = {
            { name = "Start KOReader", action = "/mnt/us/koreader/koreader.sh" },
            { name = "Start SSH server", action = "./bin/koreader-ext.sh" },
        } },
        { name = "KUAL", items = { { name = "collate" } } },
    } }
end
local menu = ko_menu()
local new_menu, status = KualMenu.merge(menu)
check(status == "merged", "无两项时应合并，实得 " .. tostring(status))
local ko = new_menu.items[1]
check(#ko.items == 4, "KOReader 子菜单应为 4 项（自身 2 + 迁入 2），实得 " .. #ko.items)
local first = ko.items[1]
check(first and first.name == "Start weread only" and first.priority == 1
    and first.action == "/mnt/us/weread/k4weread.sh" and first.params == "start",
    "第 1 位必须是 Start weread only（priority 1），实得 "
    .. tostring(first and first.name) .. "/" .. tostring(first and first.priority))
local second = ko.items[2]
check(second and second.name == "Start WeRead (BasedDK)"
    and second.action == "/mnt/us/weread/start.sh" and second.exitmenu == true,
    "第 2 位必须是本仓 app 启动项（BasedDK，exitmenu:true），实得 "
    .. tostring(second and second.name) .. "/" .. tostring(second and second.action))
check(ko.items[3].name == "Start KOReader" and ko.items[4].name == "Start SSH server",
    "KOReader 自身条目必须原样保留在后，实得 "
    .. tostring(ko.items[3].name) .. "/" .. tostring(ko.items[4].name))
check(new_menu.items[2].name == "KUAL" and #new_menu.items == 2,
    "顶层其它条目不得增删，实得 " .. tostring(#new_menu.items) .. " 项")

-- 2) 幂等归一化：重复合并无重复、位次不变
new_menu, status = KualMenu.merge(new_menu)
check(status == "merged" and #new_menu.items[1].items == 4
    and new_menu.items[1].items[1].name == "Start weread only",
    "重复合并必须幂等（仍 4 项且位次不变），实得 " .. tostring(status) .. "/"
    .. tostring(#new_menu.items[1].items))

-- 3) 旧位归一：已合并成末位+旧优先级的菜单（真机 11-28 迁移初版形态）
--    重跑 merge 必须自动归位到第 1 位 + priority 1，且不产生重复
menu = ko_menu()
table.insert(menu.items[1].items, 7, { name = "Start weread only", priority = 3,
    action = "/mnt/us/weread/k4weread.sh", params = "start", status = false })
new_menu, status = KualMenu.merge(menu)
check(status == "merged" and new_menu.items[1].items[1].priority == 1
    and new_menu.items[1].items[1].name == "Start weread only"
    and #new_menu.items[1].items == 4,
    "旧位/旧优先级的迁入项必须归位第 1 位且不重复，实得 "
    .. tostring(new_menu.items[1].items[1].priority) .. "/"
    .. tostring(#new_menu.items[1].items))

-- 4) 无 KOReader 节点：拒绝合并（不得凭空造节点）
new_menu, status = KualMenu.merge({ items = { { name = "其它", items = {} } } })
check(status == "no-koreader-node" and #new_menu.items == 1,
    "无 KOReader 节点应拒绝，实得 " .. tostring(status))

-- 5) 坏输入：拒绝且不崩
new_menu, status = KualMenu.merge(nil)
check(status == "bad-menu", "nil 应判 bad-menu，实得 " .. tostring(status))
new_menu, status = KualMenu.merge({ items = "x" })
check(status == "bad-menu", "items 非表应判 bad-menu，实得 " .. tostring(status))
new_menu, status = KualMenu.merge({ items = { { name = "KOReader" } } })
check(status == "no-koreader-node", "KOReader 无子表应拒绝，实得 " .. tostring(status))

-- 6) KOReader 子菜单空表：两项都插入
new_menu, status = KualMenu.merge({ items = { { name = "KOReader", items = {} } } })
check(status == "merged" and #new_menu.items[1].items == 2,
    "空子菜单应插入两项，实得 " .. tostring(status) .. "/"
    .. tostring(new_menu.items[1] and #new_menu.items[1].items))

print("kual_menu done: " .. (fails == 0 and "ALL PASS" or "FAILS=" .. fails)
    .. " (fails=" .. fails .. ")")
return fails
