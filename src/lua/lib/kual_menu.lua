-- kual_menu.lua — KUAL 菜单合并（纯函数，主机可测）。
--
-- 用户口径 2026-11-28（两轮澄清合并）：KOReader 子菜单里
--   第 1 位 = 「Start weread only」（KOReader weread_K4 插件 weread-only 模式：
--     k4weread.sh start 先 touch /mnt/us/k4weread/launch.flag 再 exec
--     koreader.sh --kual，插件初始化消费 flag 直接开书架；脚本收编至
--     /mnt/us/weread/k4weread.sh，菜单项绝对路径指向）；
--   第 2 位 = 「Start WeRead (BasedDK)」（本仓 weread-dyn 原生客户端，
--     /mnt/us/weread/start.sh v5 setsid 链）。
-- 顶层 k4weread 与 weread（isword 遗留）扩展已删除（deploy-kual 负责）。
-- 标签必须保持 ASCII：KDK-1.0 KUAL 的中文标签走 C-3 font-run 渲染路径，设备上
-- 未验证（k4weread.sh 头注释明示，勿改中文名）。
--
-- merge 是**归一化**而非一次性插入：同名旧项先移除再按当前定义插到目标位——
-- 菜单项定义升级（如本轮把 weread-only 从末尾/优先级3调到首位/优先级1）后，
-- 重跑 deploy 即自动归位，已合并过的设备菜单不需要手工清理。
local M = {}

M.WEREAD_ONLY_NAME = "Start weread only"
M.WEREAD_ONLY_ITEM = {
    name = M.WEREAD_ONLY_NAME,
    priority = 1,                       -- 第 1 位（KUAL 按优先级升序排，数组首位兜底）
    action = "/mnt/us/weread/k4weread.sh",
    params = "start",
    status = false,
    -- 不写 exitmenu：原 k4weread 项即无此字段（KUAL onStop 自杀退出机制同款）
}

M.APP_NAME = "Start WeRead (BasedDK)"
M.APP_ITEM = {
    name = M.APP_NAME,
    priority = 2,
    action = "/mnt/us/weread/start.sh", -- 本仓 weread-dyn（v5 setsid 链）
    exitmenu = true,                    -- 点击后 KUAL 先自杀退出（v2 教训，见 start.sh 头注释）
    status = false,
}

-- 返回 (menu, status)：status = merged | no-koreader-node | bad-menu。
-- merged 时 menu 可写回；其余状态调用方不得写盘（宁可不动，别写坏别人的菜单）。
function M.merge(menu)
    if type(menu) ~= "table" or type(menu.items) ~= "table" then
        return menu, "bad-menu"
    end
    for _, top in ipairs(menu.items) do
        if top.name == "KOReader" and type(top.items) == "table" then
            local items = top.items
            for i = #items, 1, -1 do
                if items[i].name == M.WEREAD_ONLY_NAME or items[i].name == M.APP_NAME then
                    table.remove(items, i)
                end
            end
            table.insert(items, 1, M.WEREAD_ONLY_ITEM)
            table.insert(items, 2, M.APP_ITEM)
            return menu, "merged"
        end
    end
    return menu, "no-koreader-node"
end

return M
