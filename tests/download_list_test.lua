-- Download manifest/list_books/list_downloaded_chapters 的主机测（SPOOL 注入 tmp）。
--
-- 为什么值得写：「已下载书目」和「运行状态」两屏的数据全部出自这三个函数。它们的
-- 故障面在过滤语义上：list_books 收录"有 manifest 或数字目录且有正文"（垃圾目录不得混入，
-- 但 CB_ 型真书必须在列）、
-- list_downloaded_chapters 必须是 manifest ∩ spool（manifest 有但没落盘的章不算
-- 已下载）、排序口径是 last_download 降序（最近下载的排最上）。这些错了，
-- 用户看到的是假清单——比空清单更误导。
--
-- 契约：suite 返回失败计数（勿 os.exit）。

local fails = 0
local function check(cond, msg)
    if not cond then
        print("FAIL download_list_test: " .. msg)
        fails = fails + 1
    end
end

local DIR = "/tmp/wr_dl_list_test_" .. tostring(os.time())
os.execute("mkdir -p '" .. DIR .. "'")
os.execute("rm -rf '" .. DIR .. "'/*")

package.loaded.download = nil
local Download = require("download")
Download.SPOOL = DIR

local CHS = {
    { chapterIdx = 1, chapterUid = "u1", title = "第一章", wordCount = 100 },
    { chapterIdx = 2, chapterUid = "u2", title = "第二章", wordCount = 200 },
    { chapterIdx = 3, chapterUid = "u3", title = "第三章", wordCount = 300 },
}

-- 1) save_manifest → load_manifest 回读（含 last_download 与裁剪后的章表）
check(Download.save_manifest("10101", "测试书甲", CHS), "save_manifest 应返回真")
local m = Download.load_manifest("10101")
check(m ~= nil, "load_manifest 应能回读")
check(m.bookId == "10101" and m.title == "测试书甲", "bookId/title 应原样保存")
check(#m.chapters == 3 and m.chapters[2].title == "第二章", "章表应完整保存")
check(m.chapters[1].chapterUid == "u1", "chapterUid 应保存（离线阅读不需要重新拉目录）")
check(type(m.last_download) == "number", "last_download 应是时间戳")

-- 2) save_chapter 落盘 → list_books 计数/字节/排序
local time_orig = os.time
local fake_t = time_orig()
os.time = function() fake_t = fake_t + 10; return fake_t end   -- 每次保存错开 10 秒
Download.save_manifest("20202", "测试书乙", CHS)
local ok = Download.save_chapter("10101", 1, "第一章", "正文甲一")
check(ok, "save_chapter 应成功")
Download.save_chapter("10101", 3, "第三章", "正文甲三")

-- 3) list_books：数字目录（有 manifest）都列出；10101 = 2 章、字节为正文和
local books = Download.list_books()
check(#books == 2, "10101+20202 两个数字目录都应列出，实得 " .. #books)
local b1
for _, b in ipairs(books) do if b.bookId == "10101" then b1 = b end end
check(b1 ~= nil, "10101 应在列")
check(b1.title == "测试书甲", "title 应取 manifest")
check(b1.chapters_total == 3, "chapters_total 应取 manifest 章数，实得 " .. tostring(b1.chapters_total))
check(b1.chapters_down == 2, "chapters_down 应数 spool 文件，实得 " .. tostring(b1.chapters_down))
check(b1.bytes == #("正文甲一") + #("正文甲三"), "bytes 应为正文文件大小和，实得 " .. tostring(b1.bytes))

-- 4) 非 manifest 目录（无 bookId 键）不得崩溃：load_manifest 返回 nil → title 回退 id
os.execute("mkdir -p '" .. DIR .. "/999' && echo x > '" .. DIR .. "/999/001.txt'")
books = Download.list_books()
check(#books == 3, "无 manifest 的数字目录也应列出（回退显示），实得 " .. #books)
local b999
for _, b in ipairs(books) do if b.bookId == "999" then b999 = b end end
check(b999 ~= nil and b999.title == "999", "无 manifest 时 title 应回退为目录 id")
check(b999.chapters_down == 1, "无 manifest 但有 spool 文件仍应计数")

-- 5) list_downloaded_chapters = manifest ∩ spool（按 chapterIdx 升序，带 manifest 标题）
local dls = Download.list_downloaded_chapters("10101")
check(#dls == 2, "manifest 3 章 ∩ spool 2 章 = 2，实得 " .. #dls)
check(dls[1].chapterIdx == 1 and dls[1].title == "第一章", "升序排列且标题来自 manifest")
check(dls[2].text == "正文甲三", "text 应为 spool 原文")
check(Download.list_downloaded_chapters("20202") ~= nil and
    #Download.list_downloaded_chapters("20202") == 0, "B2 有 manifest 无 spool = 空清单")

-- 6) 排序口径：last_download 降序（B3 写在最晚 → 排最前）
Download.save_manifest("30303", "测试书丙", CHS)   -- 时间错开 → 必然最新
Download.save_chapter("30303", 2, "第二章", "正文丙二")
books = Download.list_books()
check(books[1].bookId == "30303", "最近下载的应排最前，实得 " .. tostring(books[1].bookId))
check(books[#books].bookId == "999", "无 manifest（last_download=0）排末尾")

-- 7) 删除原语：单章/整书/全部（守卫 + 文件真删）
check(Download.delete_chapter("10101", 3), "删除已有章应成功")
check(#Download.list_downloaded_chapters("10101") == 1, "删后余 1 章")
check(Download.delete_chapter("10101", 3) == false, "重复删不存在的章应拒绝")
check(Download.delete_book("10101"), "删除整书应成功")
check(Download.delete_book("not-a-number") == false, "非数字 id 必须拒绝（路径守卫）")
local gone = io.open(DIR .. "/10101/manifest.json")
check(gone == nil, "整书删除后目录应消失")

local ok_all = Download.delete_all()
check(ok_all ~= false, "清空全部应执行")
check(#Download.list_books() == 0, "清空后清单应为空")

-- 7b) 收录判据：CB_ 型真书（有 manifest）必须列出，垃圾目录不得混入。
--     旧判据"只认纯数字目录"把用户那本图片书（CB_2H6B…）整个从「已下载」抹掉，
--     连带删除入口也被纯数字守卫堵死。
Download.save_manifest("CB_2H6Btest", "图片书", CHS)
Download.save_chapter("CB_2H6Btest", 1, "第一章", "正文")
os.execute("mkdir -p '" .. DIR .. "/junk-dir' && echo x > '" .. DIR .. "/junk-dir/notes'")
books = Download.list_books()
local cb, junk
for _, b in ipairs(books) do
    if b.bookId == "CB_2H6Btest" then cb = b end
    if b.bookId == "junk-dir" then junk = b end
end
check(cb ~= nil, "CB_ 型 bookId（真书）应出现在已下载列表，实得 " .. #books .. " 本")
check(cb ~= nil and cb.title == "图片书", "CB_ 书 title 应取 manifest")
check(cb ~= nil and cb.chapters_down == 1, "CB_ 书应统计 spool 章数")
check(junk == nil, "无 manifest 的非数字垃圾目录不得混入")
check(Download.delete_book("a'b") == false, "含单引号的 id 必须拒绝（rm -rf 拼接守卫）")
check(Download.delete_book("../..") == false, "路径穿越 id 必须拒绝")
check(Download.delete_book("CB_2H6Btest"), "CB_ 型真书应可删除（旧纯数字守卫会堵死删除入口）")
check(io.open(DIR .. "/CB_2H6Btest/manifest.json") == nil, "删除后 CB_ 书目录应消失")

-- 7c) 书名/章节名分界：progress.title 存的是章节名，历史上被当书名写进 manifest，
--     三本书的「已下载」因此显示成章节名（真机实证：封面/序/书名页）。
--     钉住：title_in_catalog 判定 + list_books 给嫌疑书打标（回填用它自愈）
--     + author 随 manifest 落盘（epub dc:creator 数据源）。
check(Download.title_in_catalog("第一章", CHS) == true, "章节名应判定为在目录内")
check(Download.title_in_catalog("测试书甲", CHS) == false, "书名不应判成章节名")
check(Download.title_in_catalog("", CHS) == false, "空串不算章节名")
check(Download.title_in_catalog("第一章", nil) == false, "无目录不算章节名")
Download.save_manifest("40404", "第一章", CHS, "某作者")    -- 污染形态：title=章节名
Download.save_manifest("40405", "正常的书名", CHS, "某作者")
books = Download.list_books()
local b404, b405
for _, b in ipairs(books) do
    if b.bookId == "40404" then b404 = b end
    if b.bookId == "40405" then b405 = b end
end
check(b404 ~= nil and b404.title_suspect == true,
    "title=章节名的 manifest 必须标为嫌疑（回填自愈的触发依据）")
check(b405 ~= nil and not b405.title_suspect, "正常书名不得标嫌疑")
local m405 = Download.load_manifest("40405")
check(m405.author == "某作者", "author 应随 manifest 落盘，实得 " .. tostring(m405.author))

-- 7d) 上报侧懒抽 psvts：缓存命中的会话没有 psvts（ensure_chapter 缓存路径零网络），
--     rt 上报没它就是匿名写（真机 11-23/11-24 实证整场 NO-PSVTS、时长页不涨）。
--     钉住 ensure_session_psvts：成功填三元组、失败不伪造、tried 单次不重试。
do
    local fetch_calls = 0
    local orig_fetch = Download.fetch_psvts
    Download.fetch_psvts = function(_id)
        fetch_calls = fetch_calls + 1
        return "psvts-x", 200, { pclts = "pc-x", token = "tk-x" }
    end
    local sess = Download.new_session()
    check(sess.psvts == nil and sess.tried == false,
        "新会话应无 psvts（缓存零网络是设计）")
    local p1 = Download.ensure_session_psvts("99999", sess)
    check(p1 == "psvts-x" and sess.psvts == "psvts-x", "懒抽应把 psvts 填进会话")
    check(sess.pclts == "pc-x" and sess.token == "tk-x",
        "pclts/token 应随同一次请求留存")
    Download.ensure_session_psvts("99999", sess)
    check(fetch_calls == 1, "tried 单次语义：同会话第二次不再发请求，实得 " .. fetch_calls)
    local sess2 = Download.new_session()
    Download.fetch_psvts = function(_id)
        fetch_calls = fetch_calls + 1
        return nil, "reader page failed"
    end
    local p2 = Download.ensure_session_psvts("99999", sess2)
    check(p2 == nil and sess2.psvts == nil, "抽取失败不得伪造 psvts")
    local p3 = Download.ensure_session_psvts("99999", sess2)
    check(p3 == nil and fetch_calls == 2, "失败后不重试（单次语义），实得 " .. fetch_calls)
    Download.fetch_psvts = orig_fetch
end

-- 7e) title_ok 确认位：shelf 确认过的合法同形书名（书名=章名，如散文集《我为什么
--     写作》，真机探针实证 healed 后仍 suspect=true）不再背嫌疑；未确认的同形
--     照旧打标；旧 manifest 无此字段语义不变。
Download.save_manifest("50505", "第一章", CHS, "同形作者", true)   -- 同形 + shelf 已确认
Download.save_manifest("50506", "第一章", CHS, "同形作者")         -- 同形未确认
books = Download.list_books()
local b505, b506
for _, b in ipairs(books) do
    if b.bookId == "50505" then b505 = b end
    if b.bookId == "50506" then b506 = b end
end
check(b505 ~= nil and not b505.title_suspect,
    "shelf 确认（title_ok）的同形书名不得标嫌疑")
check(b506 ~= nil and b506.title_suspect == true,
    "未确认的同形书名照旧标嫌疑（自愈触发依据仍在）")
check(Download.load_manifest("50505").title_ok == true, "title_ok 应随 manifest 落盘")
check(Download.load_manifest("40405").title_ok == nil,
    "不带确认位不得伪造字段（旧 manifest 语义不变）")

-- 9) backfill_assets 的标记覆盖核对（经 ensure_chapter 缓存路径驱动）：
--    数字 ID 书的 gateway tar 成员哈希与正文 src 不同源（真机 3300116649 实证），
--    tar 解包"成功"但落盘名对不上标记 → 必须掉到按 src URL 的远端通道。
do
    local saved_asset_dir_const = Download.ASSET_DIR
    Download.ASSET_DIR = DIR .. "/imgcache"
    local img_calls = {}
    local orig_a = Download.ensure_chapter_assets
    local orig_i = Download.ensure_chapter_images
    Download.save_manifest("60606", "有图书", CHS, nil)
    Download.save_chapter("60606", 1, "第一章", "图前\1IMG:want-a.jpg\1图后")
    local wdir = Download.asset_dir("60606", "u1")
    os.execute("mkdir -p '" .. wdir .. "'")
    local put = function()
        local f = io.open(wdir .. "/want-a.jpg", "wb")
        if f then f:write("X") f:close() end
    end
    local clear = function() os.execute("rm -f '" .. wdir .. "/want-a.jpg'") end
    Download.ensure_chapter_images = function() img_calls[#img_calls + 1] = true return nil end
    -- 覆盖情形：目录里有标记名文件 → 不再走远端
    put()
    Download.ensure_chapter_assets = function() return wdir end
    Download.ensure_chapter("60606", CHS, 1, nil)
    check(#img_calls == 0, "标记已被覆盖时不得再走远端通道，实得 " .. #img_calls)
    -- 假成功情形：tar 通道"成功"但解包名对不上标记 → 必须走远端
    clear()
    Download.ensure_chapter("60606", CHS, 1, nil)
    check(#img_calls == 1, "tar 成员名与标记不同源时必须掉到远端通道，实得 " .. #img_calls)
    -- tar 失败情形：同样走远端
    Download.ensure_chapter_assets = function() return nil, "tar fetch failed" end
    Download.ensure_chapter("60606", CHS, 1, nil)
    check(#img_calls == 2, "tar 失败时走远端通道，实得 " .. #img_calls)
    Download.ensure_chapter_assets = orig_a
    Download.ensure_chapter_images = orig_i
    Download.ASSET_DIR = saved_asset_dir_const
    os.execute("rm -rf '" .. wdir .. "'")
end

-- 10) 全书页码：每章页数缓存（cfg 签名不符清零）+ book_page_pos（真值+自校准估算）
do
    local CHS10 = { { chapterIdx = 1, wordCount = 350 },
        { chapterIdx = 2, wordCount = 700 }, { chapterIdx = 3, wordCount = 0 } }
    Download.record_chapter_pages("70707", 2, 9)
    local pos = Download.book_page_pos("70707", CHS10, 2)
    -- ch2 真值 9 页 & wc=700 → 校准 wpp=700/9≈77.8；ch1 est=floor(350/77.8+0.5)=5；ch3 wc=0→1
    check(pos.before == 5 and pos.total == 15,
        "全书位置应=真值+校准估算（before=5 total=15），实得 "
        .. tostring(pos.before) .. "/" .. tostring(pos.total))
    -- 冷缓存（未记录过的书）→ 默认每页字数兜底
    local pos2 = Download.book_page_pos("80808", {
        { chapterIdx = 1, wordCount = 3500 }, { chapterIdx = 2, wordCount = 3500 },
    }, 1)
    check(pos2.before == 0 and pos2.total == 20,
        "冷缓存按默认 wpp=350 估算（total=20），实得 "
        .. tostring(pos2.before) .. "/" .. tostring(pos2.total))
    -- cfg 签名不符（换字号/行距/边距）→ 旧页数清零，不参与计算
    local f = io.open(Download.SPOOL .. "/70707/pages.json", "w")
    f:write('{"cfg":"BOGUS","pages":{"2":99}}')
    f:close()
    local pos3 = Download.book_page_pos("70707", CHS10, 2)
    check(pos3.total ~= 15 and pos3.total > 0,
        "cfg 签名不符时旧缓存不得参与（全估算），实得 " .. tostring(pos3.total))
end

-- 8) tar 解析：512B POSIX ustar 合成字节（name/size 八进制/512 对齐）
local function tar_member(name, data)
    local f = { name, string.rep("\0", 100 - #name),
        "0000644\0", "0000000\0", "0000000\0",                    -- mode/uid/gid
        string.format("%011o\0", #data),                            -- size[12] @125
        string.rep(" ", 8),                                          -- chksum（解析器不校验）
        "0" .. string.rep("\0", 11) }                               -- typeflag + linkname
    local h = table.concat(f)
    h = h .. string.rep("\0", 512 - #h)
    return h .. data .. string.rep("\0", (512 - #data % 512) % 512)
end
local tar_bytes = tar_member("a.png", "PNGDATA") .. tar_member("b.jpg", "JPGBYTES")
    .. string.rep("\0", 1024)
local entries = Download._tar_entries(tar_bytes)
check(#entries == 2, "tar 应解析出 2 个成员，实得 " .. #entries)
check(entries[1].name == "a.png" and entries[1].data == "PNGDATA", "成员名与内容应一致")
check(entries[2].data == "JPGBYTES", "第二个成员应完整（512 对齐后偏移正确）")

os.execute("rm -rf '" .. DIR .. "'")
print("download_list_test done: " .. (fails == 0 and "ALL PASS" or "FAILS=" .. fails) .. " (fails=" .. fails .. ")")
return fails
