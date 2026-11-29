#!/bin/bash
# 变异测试：瞬坏分片重试（真机 ch9 Shard MD5 mismatch）。目标：shard_retry_test。
# 纪律：先跑基线；输出落文件；trap 还原；末尾比对备份。
set -u
cd "$(cd "$(dirname "$0")/.." && pwd)"

cp src/lua/download.lua /tmp/mutshr.download.orig
restore() { cp /tmp/mutshr.download.orig src/lua/download.lua; }
trap restore EXIT

LUAENV=(env LUA_PATH='src/lua/lib/?.lua;src/lua/?.lua;;')
MUT=/tmp/mut_shard_out.txt
LOG=/tmp/mut_shard_run.txt
: > "$MUT"

py() {
python3 - "$1" "$2" "$3" <<'EOF'
import sys
op, np, path = sys.argv[1], sys.argv[2], sys.argv[3]
old, new = open(op, encoding="utf-8").read(), open(np, encoding="utf-8").read()
s = open(path, encoding="utf-8").read()
if old not in s:
    print("PATCH-NOT-FOUND [" + repr(old[:60]) + "]"); sys.exit(3)
open(path, "w", encoding="utf-8").write(s.replace(old, new, 1))
EOF
}

run_suite() { "${LUAENV[@]}" timeout 120 lua5.1 tests/shard_retry_test.lua > "$LOG" 2>&1; }

run_suite
if [ $? -ne 0 ]; then
  echo "BASELINE-FAIL" >> "$MUT"; head -5 "$LOG" >> "$MUT"
else
  run_case() {
    local name="$1" old="$2" new="$3"
    restore
    printf '%s' "$old" > /tmp/mutshr.old
    printf '%s' "$new" > /tmp/mutshr.new
    if ! out=$(py /tmp/mutshr.old /tmp/mutshr.new src/lua/download.lua); then
      echo "$name: PATCH-FAIL $out" >> "$MUT"; return
    fi
    run_suite
    local rc=$?
    local res first
    res=$(grep -ac '^FAIL\|^RUN-FAIL' "$LOG")
    first=$(grep -a '^FAIL\|^RUN-FAIL' "$LOG" | head -1)
    if [ "$rc" -ne 0 ] || [ "$res" != "0" ]; then
      echo "$name: KILLED (rc=$rc fails=$res) :: $first" >> "$MUT"
    else
      echo "$name: SURVIVED" >> "$MUT"
    fi
  }

  # txt 路径：把重试分支短路掉
  run_case S1_txt_no_retry \
    'local ok2, t0b, t1b = pcall(function()' \
    'local ok2, t0b, t1b = false, nil, nil if false then return end local function _dead()'

  # epub 路径：把重试分支短路掉
  run_case S2_epub_no_retry \
    'local ok2, retry = pcall(function()' \
    'local ok2, retry = false, nil if false then return end local function _dead()'
fi

restore
cmp -s /tmp/mutshr.download.orig src/lua/download.lua \
  && echo "RESTORE-OK" >> "$MUT" || echo "RESTORE-MISMATCH" >> "$MUT"
echo "mutation results: $MUT"
grep -a 'SURVIVED\|PATCH-FAIL\|BASELINE-FAIL\|RESTORE-MISMATCH' "$MUT" || true
