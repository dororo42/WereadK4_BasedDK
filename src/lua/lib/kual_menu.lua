-- kual_menu.lua — KUAL 菜单合并（纯函数，主机可测）。
--
-- 用户口径 2026-11-28（三轮澄清合并）：
--   KUAL 顶层第 1 位 = 「Start WeRead (BasedDK)」（本仓 weread-dyn 原生客户端，
--     /mnt/us/weread/start.sh v5 setsid 链，exitmenu:true）；
--   KOReader 子菜单第 1 位 = 「Start weread only」（KOReader weread_K4 插件
--     weread-only 模式：k4weread.sh start 先 touch /mnt/us/k4weread/launch.flag
--     再 exec koreader.sh --kual，插件初始化消费 flag 直接开书架；脚本收编至
--     /mnt/us/weread/k4weread.sh，菜单项绝对路径指向）。
-- 顶层 k4weread 与 weread（isword 遗留）扩展已删除（deploy-kual 负责）。
-- 标签必须保持 ASCII：KDK-1.0 KUAL 的中文标签走 C-3 font-run 渲染路径，设备上
-- 未验证（k4weread.sh 头注释明示，勿改中文名）。
--
-- merge 是**跨层归一化**而非一次性插入：两个名字先从任意层级移除（防跨层残留），
-- 再按当前定义插到目标位——菜单项定义/层级升级（如本轮 app 从 KOReader 子菜单
-- 提到顶层）后，重跑 deploy 即自动归位，已合并过的设备菜单不需要手工清理。
local M = {}

M.APP_NAME = "Start WeRead (BasedDK)"
M.APP_ITEM = {
    name = M.APP_NAME,
    priority = 0,                       -- 与 KOReader 根项同级；数组首位兜底
    action = "/mnt/us/weread/start.sh", -- 本仓 weread-dyn（v5 setsid 链）
    exitmenu = true,                    -- 点击后 KUAL 先自杀退出（v2 教训，见 start.sh 头注释）
    status = false,
}

M.WEREAD_ONLY_NAME = "Start weread only"
M.WEREAD_ONLY_ITEM = {
    name = M.WEREAD_ONLY_NAME,
    priority = 1,                       -- KOReader 子菜单第 1 位（数组首位兜底）
    action = "/mnt/us/weread/k4weread.sh",
    params = "start",
    status = false,
    -- 不写 exitmenu：原 k4weread 项即无此字段（KUAL onStop 自杀退出机制同款）
}

-- 返回 (menu, status)：status = merged | no-koreader-node | bad-menu。
-- app 项无条件放顶层（不依赖 KOReader 节点）；weread-only 仅在 KOReader 子菜单
-- 存在时放其第 1 位，节点缺失则跳过并在 status 里如实说明。其余状态调用方不得
-- 写盘（宁可不动，别写坏别人的菜单）。
function M.merge(menu)
    if type(menu) ~= "table" or type(menu.items) ~= "table" then
        return menu, "bad-menu"
    end
    -- 任意层级移除同名旧项（顶层 + KOReader 子菜单各扫一遍）
    for i = #menu.items, 1, -1 do
        if menu.items[i].name == M.APP_NAME or menu.items[i].name == M.WEREAD_ONLY_NAME then
            table.remove(menu.items, i)
        end
    end
    local has_node = false
    for _, top in ipairs(menu.items) do
        if top.name == "KOReader" and type(top.items) == "table" then
            has_node = true
            for i = #top.items, 1, -1 do
                if top.items[i].name == M.APP_NAME or top.items[i].name == M.WEREAD_ONLY_NAME then
                    table.remove(top.items, i)
                end
            end
            table.insert(top.items, 1, M.WEREAD_ONLY_ITEM)
        end
    end
    table.insert(menu.items, 1, M.APP_ITEM)
    return menu, has_node and "merged" or "no-koreader-node"
end

return M
