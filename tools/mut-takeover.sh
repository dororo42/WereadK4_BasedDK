#!/bin/bash
# 变异测试：接手审查批（分页缓存签名/续期 Cookie/路径护栏/图片标记/登录态/UTF-8/测宽/删除回执）。
# 目标套件：takeover_fixes_test（tf）+ menu_ui_test（ui）。
# 纪律同 mut-dl-batch：先跑未变异基线；输出落文件；trap 还原；末尾比对备份。
set -u
cd "$(cd "$(dirname "$0")/.." && pwd)"

FILES=(lua/download.lua lua/lib/html_text.lua lua/auth.lua lua/reader.lua
       lua/lib/downloaded.lua)
for f in "${FILES[@]}"; do cp "src/$f" "/tmp/muttake.$(basename "$f").orig"; done
restore() {
  for f in "${FILES[@]}"; do cp "/tmp/muttake.$(basename "$f").orig" "src/$f"; done
}
trap restore EXIT

LUAENV=(env LUA_PATH='src/lua/lib/?.lua;src/lua/?.lua;;')
MUT=/tmp/mut_takeover_out.txt
LOG=/tmp/mut_takeover_run.txt
: > "$MUT"

py() {  # old/new 放文件里传，避免 shell 单引号在 os.execute("mkdir -p '…'") 上被吃掉
python3 - "$1" "$2" "$3" <<'EOF'
import sys
old_path, new_path, path = sys.argv[1], sys.argv[2], sys.argv[3]
old = open(old_path, encoding="utf-8").read()
new = open(new_path, encoding="utf-8").read()
s = open(path, encoding="utf-8").read()
if old not in s:
    print("PATCH-NOT-FOUND [" + repr(old[:60]) + "]"); sys.exit(3)
open(path, "w", encoding="utf-8").write(s.replace(old, new, 1))
EOF
}

run_suite() {
  case "$1" in
    tf) "${LUAENV[@]}" timeout 120 lua5.1 tests/takeover_fixes_test.lua > "$LOG" 2>&1 ;;
    ui) "${LUAENV[@]}" timeout 120 lua5.1 tests/menu_ui_test.lua > "$LOG" 2>&1 ;;
  esac
}

BASE_OK=1
for sp in tf ui; do
  run_suite "$sp"
  if [ $? -ne 0 ]; then
    echo "BASELINE-FAIL testspace=$sp" >> "$MUT"
    head -5 "$LOG" >> "$MUT"
    BASE_OK=0
  fi
done

if [ "$BASE_OK" -eq 1 ]; then
  run_case() {
    local name="$1" file="$2" testspace="$3" old="$4" new="$5"
    restore
    printf '%s' "$old" > /tmp/muttake.old
    printf '%s' "$new" > /tmp/muttake.new
    if ! out=$(py /tmp/muttake.old /tmp/muttake.new "src/$file"); then
      echo "$name: PATCH-FAIL $out" >> "$MUT"
      return
    fi
    run_suite "$testspace"
    local rc=$?
    local res first
    res=$(grep -ac '^FAIL\|^RUN-FAIL' "$LOG")
    first=$(grep -a '^FAIL\|^RUN-FAIL' "$LOG" | head -1)
    if [ $rc -ne 0 ] || [ "$res" != "0" ]; then
      echo "$name: KILLED (rc=$rc fails=$res) :: $first" >> "$MUT"
    else
      echo "$name: SURVIVED (护栏失效)" >> "$MUT"
    fi
  }

  # 1) 分页签名回退：漏掉 margin_top / 字体（两个独立变异）
  run_case T1_sig_margin_off lua/download.lua tf \
    'tostring(c.margin_x), tostring(c.margin_top), tostring(fp))' \
    'tostring(c.margin_x), "CONST", tostring(fp))'
  run_case T2_sig_font_off lua/download.lua tf \
    'tostring(c.margin_x), tostring(c.margin_top), tostring(fp))' \
    'tostring(c.margin_x), tostring(c.margin_top), "CONST")'

  # 2) 续期重试不重新取盘上凭据（两处重试，逐处杀）
  run_case T3_renew_stale_cookie lua/download.lua tf \
    'reload_auth()          -- renew 已原子换盘：不重读就仍拿旧 skey 重试，等于没修' \
    '-- stale cookie retry'
  run_case T4_renew_stale_cookie2 lua/download.lua tf \
    'reload_auth()              -- 同上：续期重试必须带新 key' \
    '-- stale cookie retry'

  # 3) save_chapter 的 mkdir 退回裸 id（写入路径仍 path_safe → 失败）
  run_case T5_mkdir_raw_id lua/download.lua tf \
    'function Download.save_chapter(book_id, chapter_idx, title, text)
    -- 必须与 spool_path 同一口径：早先这里用裸 id mkdir、写文件却用 path_safe(id)，
    -- 带空格/引号的 id 会建错目录后 io.open 失败（本该由同一个护栏覆盖两处）。
    local dir = Download.SPOOL .. "/" .. path_safe(book_id)' \
    'function Download.save_chapter(book_id, chapter_idx, title, text)
    -- 必须与 spool_path 同一口径：早先这里用裸 id mkdir、写文件却用 path_safe(id)，
    -- 带空格/引号的 id 会建错目录后 io.open 失败（本该由同一个护栏覆盖两处）。
    local dir = Download.SPOOL .. "/" .. tostring(book_id)'

  # 4) 图片标记名退回原始 basename（%20 等编码名永远找不到文件）
  run_case T6_img_marker_raw lua/lib/html_text.lua tf \
    'return "\n\1IMG:" .. PathSafe.safe(name) .. "\1\n"' \
    'return "\n\1IMG:" .. name .. "\1\n"'

  # 5) 无 refreshToken 时抹掉既有 expired 结论
  run_case T7_auth_state_wipe lua/auth.lua tf \
    'Auth.last_renew_result = prior_result' \
    '-- wipe prior verdict'

  # 6) 页脚标题按字节硬截（劈开 UTF-8）
  run_case T8_clip_byte_split lua/reader.lua tf \
    'local out = WeRead.utf8_substr(s, chars)' \
    'local out = s:sub(1, limit)'

  # 7) 测宽 nil 不降级（corner_hint 会崩）
  run_case T9_hint_no_fallback lua/reader.lua tf \
    'local w = font_width and font_width(text)
    if type(w) == "number" and w >= 0 then return w end' \
    'local w = font_width(text)
    return w'

  # 8) 删除失败仍报成功
  run_case T10_delete_false_ok lua/lib/downloaded.lua ui \
    'toast(ft_main, ft_small, ok and "已删除本书"
                        or ("删除失败: " .. tostring(derr or "未知原因")))' \
    'toast(ft_main, ft_small, "已删除本书")'
fi

restore   # 最后一个变异仍挂在树上：先还原再比对（trap 只管异常退出）
OK=1
for f in "${FILES[@]}"; do
  cmp -s "/tmp/muttake.$(basename "$f").orig" "src/$f" || OK=0
done
[ "$OK" = 1 ] && echo "RESTORE-OK  tree identical to backups" >> "$MUT" \
  || echo "RESTORE-MISMATCH" >> "$MUT"
echo "mutation results: $MUT"
grep -a 'SURVIVED\|PATCH-FAIL\|BASELINE-FAIL\|RESTORE-MISMATCH' "$MUT" || true
