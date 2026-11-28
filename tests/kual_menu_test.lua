-- kual_menu_test — KUAL 菜单合并的纯函数主机测。
--
-- 为什么值得写：merge 直接改写 KOReader 的 menu.json——写坏它，KOReader 的
-- KUAL 入口整个消失（别人的入口，不可再生）。故障面在：非幂等（重复部署重复
-- 插入）、误删 KOReader 自身条目、坏输入写盘。全部在本测试钉死。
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

-- 1) 正常合并：KOReader 子菜单追加微信读书项，KOReader 自身条目原样保留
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
check(status == "merged", "无微信读书项应合并，实得 " .. tostring(status))
local ko = new_menu.items[1]
check(#ko.items == 3, "KOReader 子菜单应多出 1 项（2→3），实得 " .. #ko.items)
local ours = ko.items[3]
check(ours and ours.name == "Start weread only" and ours.action == "/mnt/us/weread/k4weread.sh"
    and ours.params == "start",
    "合并项必须是 Start weread only（k4weread.sh start 绝对路径），实得 "
    .. tostring(ours and ours.name) .. "/" .. tostring(ours and ours.action))
check(ours ~= nil and ours.exitmenu == nil,
    "迁入项不得写 exitmenu（原 k4weread 项语义：KUAL onStop 自杀退出），实得 "
    .. tostring(ours and tostring(ours.exitmenu)))
check(new_menu.items[2].name == "KUAL" and #new_menu.items == 2,
    "顶层其它条目不得增删，实得 " .. tostring(#new_menu.items) .. " 项")

-- 2) 幂等：重复合并不得重复插入
new_menu, status = KualMenu.merge(new_menu)
check(status == "already" and #new_menu.items[1].items == 3,
    "重复合并必须幂等（already 且仍 3 项），实得 " .. tostring(status) .. "/"
    .. tostring(#new_menu.items[1].items))

-- 3) 无 KOReader 节点：拒绝合并（不得凭空造节点）
new_menu, status = KualMenu.merge({ items = { { name = "其它", items = {} } } })
check(status == "no-koreader-node" and #new_menu.items == 1,
    "无 KOReader 节点应拒绝，实得 " .. tostring(status))

-- 4) 坏输入：拒绝且不崩
new_menu, status = KualMenu.merge(nil)
check(status == "bad-menu", "nil 应判 bad-menu，实得 " .. tostring(status))
new_menu, status = KualMenu.merge({ items = "x" })
check(status == "bad-menu", "items 非表应判 bad-menu，实得 " .. tostring(status))
new_menu, status = KualMenu.merge({ items = { { name = "KOReader" } } })
check(status == "no-koreader-node", "KOReader 无子表应拒绝，实得 " .. tostring(status))

-- 5) KOReader 子菜单空表：允许插入（空也是合法子菜单）
new_menu, status = KualMenu.merge({ items = { { name = "KOReader", items = {} } } })
check(status == "merged" and #new_menu.items[1].items == 1,
    "空子菜单应可合并，实得 " .. tostring(status))

print("kual_menu done: " .. (fails == 0 and "ALL PASS" or "FAILS=" .. fails)
    .. " (fails=" .. fails .. ")")
return fails
