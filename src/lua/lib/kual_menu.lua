-- kual_menu.lua — KUAL 菜单合并（纯函数，主机可测）。
--
-- 用户口径 2026-11-28（澄清版）：K4weread 扩展里的「Start weread only」移进
-- KOReader 扩展子菜单；k4weread 顶层项与 weread（isword 遗留独立入口）删除。
-- 「Start weread only」= KOReader weread_K4 插件的 weread-only 模式：k4weread.sh
-- start 先 touch /mnt/us/k4weread/launch.flag 再 exec koreader.sh --kual，插件
-- 初始化时消费 flag 直接开书架。脚本本体收编到 /mnt/us/weread/k4weread.sh
-- （我们的地盘，deploy 永不丢），菜单项用绝对路径指向它。
-- 标签必须保持 ASCII：KDK-1.0 KUAL 的中文标签走 C-3 font-run 渲染路径，设备上
-- 未验证（k4weread.sh 头注释明示，勿改中文名）。
local M = {}

M.ITEM_NAME = "Start weread only"
M.ITEM = {
    name = M.ITEM_NAME,
    priority = 3,
    action = "/mnt/us/weread/k4weread.sh",
    params = "start",
    status = false,
    -- 不写 exitmenu：原 k4weread 项即无此字段（KUAL onStop 自杀退出机制同款）
}

-- 返回 (menu, status)：status = merged | already | no-koreader-node | bad-menu。
-- merged/already 时 menu 可写回；其余状态调用方不得写盘（宁可不动，别写坏别人的菜单）。
function M.merge(menu)
    if type(menu) ~= "table" or type(menu.items) ~= "table" then
        return menu, "bad-menu"
    end
    for _, top in ipairs(menu.items) do
        if top.name == "KOReader" and type(top.items) == "table" then
            for _, it in ipairs(top.items) do
                if it.name == M.ITEM_NAME then return menu, "already" end
            end
            top.items[#top.items + 1] = M.ITEM
            return menu, "merged"
        end
    end
    return menu, "no-koreader-node"
end

return M
