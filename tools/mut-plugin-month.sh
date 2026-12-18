#!/bin/bash
# 变异测试：12-15~12-18 插件 v9.16 回灌三项（续期 stale / 书架 fail-closed / OPF 双向引用）。
# 目标：plugin_month_port_test。纪律：先基线；输出落文件；trap 还原；末尾比对。
set -u
cd "$(cd "$(dirname "$0")/.." && pwd)"

FILES=(lua/auth.lua lua/shelf.lua lua/lib/epub.lua)
for f in "${FILES[@]}"; do cp "src/$f" "/tmp/mutmonth.$(basename "$f").orig"; done
restore() { for f in "${FILES[@]}"; do cp "/tmp/mutmonth.$(basename "$f").orig" "src/$f"; done; }
trap restore EXIT

LUAENV=(env LUA_PATH='src/lua/lib/?.lua;src/lua/?.lua;;')
MUT=/tmp/mut_plugin_month_out.txt
LOG=/tmp/mut_plugin_month_run.txt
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

run_suite() { "${LUAENV[@]}" timeout 120 lua5.1 tests/plugin_month_port_test.lua > "$LOG" 2>&1; }

run_suite
if [ $? -ne 0 ]; then
  echo "BASELINE-FAIL" >> "$MUT"; head -5 "$LOG" >> "$MUT"
else
  run_case() {
    local name="$1" rel="$2" old="$3" new="$4"
    restore
    printf '%s' "$old" > /tmp/mutmonth.old
    printf '%s' "$new" > /tmp/mutmonth.new
    if ! out=$(py /tmp/mutmonth.old /tmp/mutmonth.new "src/$rel"); then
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

  # 12-17：无 Set-Cookie 的 succ=1 退回 expired
  run_case M1_no_cookie_stale lua/auth.lua \
    'if r.had_set_cookie == false then return "stale" end' \
    'if r.had_set_cookie == false then return "expired" end'

  # 12-15：书架 errCode 检查短路
  run_case M2_shelf_errcode lua/shelf.lua \
    'if code ~= nil and tonumber(code) ~= 0 then
        return nil, "errCode=" .. tostring(code)
    end' \
    'if false then
        return nil, "errCode=" .. tostring(code)
    end'

  # 12-15：books 数组两道护栏是冗余的（单杀一道另一道接住）——同时短路才暴露
  restore
  printf '%s' 'if type(k) ~= "number" then return nil, "books is not an array" end' > /tmp/mutmonth.old
  printf '%s' 'if false then return nil, "books is not an array" end' > /tmp/mutmonth.new
  if out=$(py /tmp/mutmonth.old /tmp/mutmonth.new src/lua/shelf.lua); then
    printf '%s' 'if total > 0 and n ~= total then return nil, "books is not an array" end' > /tmp/mutmonth.old
    if out2=$(py /tmp/mutmonth.old /tmp/mutmonth.new src/lua/shelf.lua); then
      printf '%s' 'if n ~= #books then return nil, "books has holes" end' > /tmp/mutmonth.old
      if out3=$(py /tmp/mutmonth.old /tmp/mutmonth.new src/lua/shelf.lua); then
        run_suite
        rc=$?; res=$(grep -ac '^FAIL\|^RUN-FAIL' "$LOG")
        first=$(grep -a '^FAIL\|^RUN-FAIL' "$LOG" | head -1)
        if [ "$rc" -ne 0 ] || [ "$res" != "0" ]; then
          echo "M3_shelf_array_both: KILLED (rc=$rc fails=$res) :: $first" >> "$MUT"
        else
          echo "M3_shelf_array_both: SURVIVED" >> "$MUT"
        fi
      else
        echo "M3_shelf_array_both: PATCH-FAIL $out3" >> "$MUT"
      fi
    else
      echo "M3_shelf_array_both: PATCH-FAIL $out2" >> "$MUT"
    fi
  else
    echo "M3_shelf_array_both: PATCH-FAIL $out" >> "$MUT"
  fi

  # 12-15：OPF spine 双向检查短路
  run_case M4_opf_spine lua/lib/epub.lua \
    'if spine ~= #(chapters or {}) then
        return "OPF spine count " .. spine .. " != chapters " .. #(chapters or {})
    end' \
    'if false then
        return "OPF spine count " .. spine .. " != chapters " .. #(chapters or {})
    end'
fi

restore
OK=1
for f in "${FILES[@]}"; do cmp -s "/tmp/mutmonth.$(basename "$f").orig" "src/$f" || OK=0; done
[ "$OK" = 1 ] && echo "RESTORE-OK" >> "$MUT" || echo "RESTORE-MISMATCH" >> "$MUT"
echo "mutation results: $MUT"
grep -a 'SURVIVED\|PATCH-FAIL\|BASELINE-FAIL\|RESTORE-MISMATCH' "$MUT" || true
