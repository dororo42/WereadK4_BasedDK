#!/bin/bash
# 变异测试：12-13/12-14 报告回灌五项（EPUB 完整性/Cookie 轮换/PRNG 卫生/BOM/zip 头）。
# 目标：report_port_test。纪律：先基线；输出落文件；trap 还原；末尾比对。
set -u
cd "$(cd "$(dirname "$0")/.." && pwd)"

FILES=(lua/lib/epub.lua lua/lib/cookie.lua lua/lib/protocol.lua lua/lib/html_text.lua)
for f in "${FILES[@]}"; do cp "src/$f" "/tmp/mutport.$(basename "$f").orig"; done
restore() { for f in "${FILES[@]}"; do cp "/tmp/mutport.$(basename "$f").orig" "src/$f"; done; }
trap restore EXIT

LUAENV=(env LUA_PATH='src/lua/lib/?.lua;src/lua/?.lua;;')
MUT=/tmp/mut_report_port_out.txt
LOG=/tmp/mut_report_port_run.txt
: > "$MUT"

py() {
python3 - "$1" "$2" "$3" <<'EOF'
import sys
op, np, path = sys.argv[1], sys.argv[2], sys.argv[3]
old, new = open(op, encoding="utf-8").read(), open(np, encoding="utf-8").read()
s = open(path, encoding="utf-8").read()
if old not in s:
    print("PATCH-NOT-FOUND [" + repr(old[:70]) + "]"); sys.exit(3)
open(path, "w", encoding="utf-8").write(s.replace(old, new, 1))
EOF
}

run_suite() { "${LUAENV[@]}" timeout 120 lua5.1 tests/report_port_test.lua > "$LOG" 2>&1; }

run_suite
if [ $? -ne 0 ]; then
  echo "BASELINE-FAIL" >> "$MUT"; head -5 "$LOG" >> "$MUT"
else
  run_case() {
    local name="$1" rel="$2" old="$3" new="$4"
    restore
    printf '%s' "$old" > /tmp/mutport.old
    printf '%s' "$new" > /tmp/mutport.new
    if ! out=$(py /tmp/mutport.old /tmp/mutport.new "src/$rel"); then
      echo "$name: PATCH-FAIL $out" >> "$MUT"; return
    fi
    run_suite
    local rc=$? res first
    res=$(grep -ac '^FAIL\|^RUN-FAIL' "$LOG")
    first=$(grep -a '^FAIL\|^RUN-FAIL' "$LOG" | head -1)
    if [ "$rc" -ne 0 ] || [ "$res" != "0" ]; then
      echo "$name: KILLED (rc=$rc fails=$res) :: $first" >> "$MUT"
    else
      echo "$name: SURVIVED" >> "$MUT"
    fi
  }

  # BUG-03：发布前校验短路（两层护栏分别杀）
  run_case R1_no_verify lua/lib/epub.lua \
    'local ierr = Epub.verify_entries(entries, chapters, image_names)
    if ierr then' \
    'local ierr = nil
    if ierr then'
  run_case R2_verify_always_ok lua/lib/epub.lua \
    '            return "dangling image " .. name .. " in chapter " .. tostring(ch.chapterIdx or i)' \
    '            return nil'

  # BUG-06：32 键上限重新拦住已有 key
  run_case R3_cookie_cap_regress lua/lib/cookie.lua \
    'if (cookies[name] ~= nil or count < 32) and #value <= 4096 then' \
    'if count < 32 and #value <= 4096 then'

  # 12-14：重新引入全局 randomseed
  run_case R4_global_seed lua/lib/protocol.lua \
    'local nonce_seed = os.time() % 2147483647' \
    'math.randomseed(os.time()) local nonce_seed = os.time() % 2147483647'

  # BOM：退回 Lua 5.1 无效的 \x 写法
  run_case R5_bom_broken lua/lib/html_text.lua \
    's = s:gsub("^" .. string.char(0xEF, 0xBB, 0xBF), "")  -- BOM：Lua 5.1 无 \xNN 转义' \
    's = s:gsub("^\xEF\xBB\xBF", "")'

  # zip 头：退回 Lua 5.1 无效的 \x 写法
  run_case R6_zipsig_broken lua/lib/epub.lua \
    'if head:sub(1, 4) ~= "PK\3\4" or not head:find("mimetype", 31, true) then' \
    'if head:sub(1, 4) ~= "PK\x03\x04" or not head:find("mimetype", 31, true) then'
fi

restore
OK=1
for f in "${FILES[@]}"; do cmp -s "/tmp/mutport.$(basename "$f").orig" "src/$f" || OK=0; done
[ "$OK" = 1 ] && echo "RESTORE-OK" >> "$MUT" || echo "RESTORE-MISMATCH" >> "$MUT"
echo "mutation results: $MUT"
grep -a 'SURVIVED\|PATCH-FAIL\|BASELINE-FAIL\|RESTORE-MISMATCH' "$MUT" || true
