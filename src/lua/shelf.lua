-- shelf.lua — 书架列表视图（gateway /shelf/sync → 最近阅读 50 本 · 分页 → 五向键导航）。
-- 用法：menu.lua 级联进入；也可独立 weread-dyn lua/shelf.lua（登录态必需）。
-- 交互：Up/Down 移动（50 本内回卷），Left/Right 翻页，中键选择，Back 返回（返回 nil）。
-- 为什么仍要拉全量元数据：/shelf/sync **没有分页参数**，一次响应就带回全部书目
-- （真机实测 13.9s / 4.88MB / 10187 本）；"只看最近 50 本"是用户口径（2026-11-28，
-- 原 10 本不够翻），在客户端按 readUpdateTime 降序取前 50、每屏 10 本分页。
-- 元数据必须一次拉全，正文才是按章 spool。

package.path = "/mnt/us/weread/lua/lib/?.lua;/mnt/us/weread/lua/?.lua;" .. package.path

local Api = require("api")
local Auth = require("auth")
local Fonts = require("fonts")

local Shelf = {}

local MAX_ITEMS = 50        -- 书架：最近阅读前 50 本（用户口径 2026-11-28，原 10 本）
local PAGE_ROWS = 10        -- 每屏 10 行，Left/Right 翻页（50 本 = 5 页）
local ROW_H = 52

-- 最近阅读排序（纯函数，主机单测直接打）：readUpdateTime 降序，0/缺失排最后。
-- 服务端 books 原始序 ≠ 最近阅读序（probe_shelf 实证：前 10 本是调试期旧书）。
function Shelf.by_recent(books)
    local out = {}
    for i, b in ipairs(books or {}) do out[i] = b end
    table.sort(out, function(a, b)
        local ta = tonumber(a.readUpdateTime) or 0
        local tb = tonumber(b.readUpdateTime) or 0
        return ta > tb
    end)
    return out
end

-- 2xx 错误载荷 fail-closed（插件 v9.16 12-15 书架同步修复同款）：
-- 服务端偶发把 errCode/errcode 非 0 的 JSON 塞进 200 响应；旧代码只看 books 是 table
-- 就把错误当成空书架/假书架展示。books 必须是数组（ipairs 覆盖全部键），否则拒绝。
function Shelf.valid_books_payload(data)
    if type(data) ~= "table" then return nil, "not a table" end
    local code = data.errCode or data.errcode
    if code ~= nil and tonumber(code) ~= 0 then
        return nil, "errCode=" .. tostring(code)
    end
    local books = data.books
    if type(books) ~= "table" then return nil, "books missing" end
    local n, total = 0, 0
    for k in pairs(books) do
        total = total + 1
        if type(k) ~= "number" then return nil, "books is not an array" end
        n = n + 1
    end
    -- 纯 map（零个数字键）时 #books=0；混合键时 n~=total。两者都必须拒绝，
    -- 否则 2xx 错误载荷会伪装成书架（插件 12-15 同构）。
    if total > 0 and n ~= total then return nil, "books is not an array" end
    if n ~= #books then return nil, "books has holes" end
    return books
end

local function ft_text(ft, x, y, s, fg)
    if ft then return wr.fb_text_ft(ft, x, y, s, fg) end
    return wr.fb_text(x, y, s, 2, fg)
end

local function ft_center(ft, y, s, fg)
    local w = ft and wr.font_width(ft, s) or (#s * 16)
    ft_text(ft, math.floor((wr.fb_w() - w) / 2), y, s, fg)
end

-- 单页渲染：sel 是全集绝对下标（唯一状态），页号与行区间都从它导出。
local function draw_page(books, sel, ft_main, ft_small)
    local W, H = wr.fb_w(), wr.fb_h()
    local n = #books
    -- 分页契约：books 已在 run() 里 trim 到 MAX_ITEMS(=50)，sel 是全集绝对下标，
    -- 行区间从 sel 所在页导出（每屏 PAGE_ROWS 行）。
    local page = math.floor((sel - 1) / PAGE_ROWS)
    local first = page * PAGE_ROWS + 1
    local last = math.min(n, first + PAGE_ROWS - 1)

    wr.fb_fill(0, 0, W, H, 0x00)
    ft_center(ft_main, 14, "书架", 0xFF)
    wr.fb_fill(16, 14 + 40, W - 32, 2, 0xFF)

    for idx = first, last do
        local book = books[idx]
        local y = 70 + (idx - first) * ROW_H
        if idx == sel then
            wr.fb_fill(12, y - 6, W - 24, 40, 0xFF)
            ft_text(ft_main, 22, y, tostring(book.title or "未命名"), 0x00)
        else
            ft_text(ft_main, 22, y, tostring(book.title or "未命名"), 0xFF)
        end
        local author = tostring(book.author or "")
        if author ~= "" and idx ~= sel then
            ft_text(ft_small, 440, y + 4, author, 0x60)
        end
    end

    local pages = math.max(1, math.ceil(n / PAGE_ROWS))
    ft_center(ft_small, H - 44, string.format(
        "最近阅读 %d 本 · 第%d/%d页 · 上下移动 左右翻页 中键选择 返回",
        n, page + 1, pages), 0xFF)
    wr.fb_quant()
    wr.fb_refresh(0)
    return last - first + 1
end

-- 主循环：返回选中 bookId | nil(Back 退出)
function Shelf.run()
    assert(wr.fb_open(), "fb_open failed")
    local ft_main = Fonts.load(24)
    local ft_small = Fonts.load(16)

    Auth.clear_screen("正在同步书架…")
    local data, err = Api.get_shelf()
    local books, berr = Shelf.valid_books_payload(data)
    if not books then err = berr or err end
    if books then
        books = Shelf.by_recent(books)          -- 最近阅读排序
        local trimmed = {}
        for i = 1, math.min(MAX_ITEMS, #books) do trimmed[i] = books[i] end
        books = trimmed                         -- 仅最近阅读前 50 本
    end
    if not books then
        Auth.clear_screen("书架拉取失败: " .. tostring(err or "empty"):sub(1, 50))
        local t0 = wr.millis()
        while wr.millis() - t0 < 2500 do end
        if ft_main then wr.font_close(ft_main) end
        if ft_small then wr.font_close(ft_small) end
        wr.fb_close()
        return nil, "shelf fetch failed"
    end

    local sel = 1
    local shown = draw_page(books, sel, ft_main, ft_small)

    -- SMOKE：渲染一帧 + 像素自检即退（自动化验收）
    if SMOKE then
        local m = 0
        for yy = 20, 60 do
            for xx = 200, 400 do
                local v = wr.fb_get(xx, yy)
                if v > m then m = v end
            end
        end
        print("shelf pixel-check header=" .. tostring(m))
        if ft_main then wr.font_close(ft_main) end
        if ft_small then wr.font_close(ft_small) end
        if m < 55 then print("SHELF-PIXEL-FAIL") else print("SHELF-PIXEL-PASS") end
        return nil, "smoke done, shown=" .. shown .. " books=" .. #books
    end

    local running = true
    local selected
    -- Left/Right 在单屏契约下无语义（books 恒 ≤ ROWS）：翻页分支留着就是死代码——
    -- 按下去只白刷一次屏，而"死键"在真机上的表现和坏键一模一样。
    while running do
        local key = wr.input_poll(1000, true)
        if key == "Up" then
            sel = sel - 1
            if sel < 1 then sel = #books end
            draw_page(books, sel, ft_main, ft_small)
        elseif key == "Down" then
            sel = sel + 1
            if sel > #books then sel = 1 end
            draw_page(books, sel, ft_main, ft_small)
        elseif key == "Left" then
            local pages = math.max(1, math.ceil(#books / PAGE_ROWS))
            local pg = math.floor((sel - 1) / PAGE_ROWS) - 1
            if pg < 0 then pg = pages - 1 end
            sel = pg * PAGE_ROWS + 1
            draw_page(books, sel, ft_main, ft_small)
        elseif key == "Right" then
            local pages = math.max(1, math.ceil(#books / PAGE_ROWS))
            local pg = math.floor((sel - 1) / PAGE_ROWS) + 1
            if pg > pages - 1 then pg = 0 end
            sel = pg * PAGE_ROWS + 1
            draw_page(books, sel, ft_main, ft_small)
        elseif key == "Press" then
            selected = books[sel]
            running = false
        elseif key == "Back" or key == "Menu" or key == "Home" then
            running = false
        end
    end
    if ft_main then wr.font_close(ft_main) end
    if ft_small then wr.font_close(ft_small) end
    -- fb 不在此关闭：menu 级联共享同一 fb（调用方负责生命周期）
    if selected then
        print("selected book: " .. tostring(selected.bookId) .. " " .. tostring(selected.title))
        return selected.bookId, selected
    end
    return nil
end

return Shelf

