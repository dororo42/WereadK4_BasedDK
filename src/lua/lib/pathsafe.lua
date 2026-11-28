-- pathsafe.lua — 服务端来源字符串落盘前的唯一清洗规则。
--
-- 一处决策：图片标记名（html_text）、下载落盘名（download）、目录名都用它。
-- 早先 download 自己 sanitize 落盘名、html_text 却把原始 basename 写进 \1IMG: 标记，
-- 于是带 % 的 URL（img%20a.jpg）落盘 img_20a.jpg、标记却是 img%20a.jpg，
-- reader/asset_covers_markers 按标记名找文件永远找不到（图在盘上却不显示）。

local PathSafe = {}

function PathSafe.safe(s)
    local t = tostring(s or ""):gsub("[^%w%.%-_]", "_")
    if t == "" or t == "." or t == ".." then t = "_" end
    return t
end

return PathSafe
