#!/bin/bash
# 变异测试：改坏 menu.lua 的新逻辑，看 tests/menu_ui_test.lua 是否报错。
# 输出全部落文件，绝不用 | head（上一批 SIGPIPE 打断过还原，把变异留在树里）。
set -u
cd "$(cd "$(dirname "$0")/.." && pwd)"
cp src/lua/menu.lua /tmp/menu.orig
cp src/lua/shelf.lua /tmp/shelf.orig
restore() {
  cp /tmp/menu.orig src/lua/menu.lua
  cp /tmp/shelf.orig src/lua/shelf.lua
}
trap restore EXIT

py() {
python3 - "$1" "$2" "$3" <<'EOF'
import sys
old, new, path = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(path, encoding="utf-8").read()
if old not in s:
    print("PATCH-NOT-FOUND"); sys.exit(3)
open(path, "w", encoding="utf-8").write(s.replace(old, new, 1))
EOF
}

MUT=/tmp/mut_out.txt
LOG=/tmp/mut_run.txt
: > "$MUT"
# 任意 lua 文件版（shelf/kual_menu 等非 menu 文件）：FILE TEST NAME OLD NEW
run_case_in() {
  local file="$1" test="$2" name="$3" old="$4" new="$5"
  local path="src/lua/$file"
  cp "$path" "/tmp/mut_case_in.orig"
  restore
  if ! out=$(py "$old" "$new" "$path"); then
    echo "$name: PATCH-FAIL $out" >> "$MUT"
    cp "/tmp/mut_case_in.orig" "$path"
    return
  fi
  timeout 120 lua5.1 "tests/$test" > "$LOG" 2>&1
  local rc=$? res first          # $? 必须在 local 声明的初始化器里取：裸 local 声明会把 $? 清零
  res=$(grep -ac "^FAIL" "$LOG")
  first=$(grep -a "^FAIL\|RUN-FAIL\|error" "$LOG" | head -1 | cut -c1-110)
  if [ "$rc" -ne 0 ] || [ "${res:-0}" -gt 0 ]; then
    echo "$name: KILLED (rc=$rc fails=$res) :: $first" >> "$MUT"
  else
    echo "$name: *** SURVIVED ***" >> "$MUT"
  fi
  cp "/tmp/mut_case_in.orig" "$path"
  restore
}
run_case() {
  local name="$1" old="$2" new="$3"
  restore
  if ! out=$(py "$old" "$new" src/lua/menu.lua); then
    echo "$name: PATCH-FAIL $out" >> "$MUT"
    return
  fi
  timeout 120 lua5.1 tests/menu_ui_test.lua > "$LOG" 2>&1
  local res first
  res=$(grep -ac "^FAIL menu_ui" "$LOG")
  first=$(grep -a "^FAIL menu_ui\|RUN-FAIL\|error" "$LOG" | head -1 | cut -c1-110)
  if [ "${res:-0}" -gt 0 ]; then
    echo "$name: KILLED ($res fails) :: $first" >> "$MUT"
  else
    echo "$name: *** SURVIVED ***" >> "$MUT"
  fi
  restore
}

run_case M1_reject_bad_font 'if not ft then' 'if false and not ft then'
# M2（更新到现行代码）：设置切字体的「菜单自身立即换面」——不重开句柄=预览死键
run_case M2_no_immediate_swap \
  $'wr.font_close(ft_main)\n              ft_main = Fonts.load(24)' \
  $'wr.font_close(ft_main)\n              ft_main = ft_main'
run_case M3_sync_gate_ignored 'if not force and Config.load().progress_sync == false then' 'if false then'
run_case M4_percent_denominator 'Report.position_of(chapters, rec.chapter_idx, rec.page, rec.total_pages)' 'Report.position_of(chapters, rec.chapter_idx, rec.page, rec.page)'
run_case M5_jump_even_if_local 'if side ~= "remote" then' 'if false then'
run_case M6_manual_sync_no_force 'read_book(last, true)' 'read_book(last)'
run_case M7_fullbook_count 'count, from = math.huge, 1' 'count, from = 5, 1'
run_case M8_cancel_misreported 'stats.cancelled and "已取消" or "下载完成"' '"下载完成"'
run_case M9_tail_from_current 'local count, from = 5, pos + 1' 'local count, from = 5, pos'
run_case M10_no_last_chapter_guard 'if from > #chapters then' 'if false then'
run_case M11_failure_prints_zeros 'if not dl then' 'if false then'
# M12/M13 专测严格桩：改名/改错字段名在真机是崩溃或死键，静默 nil 的 mock 会漏
run_case M12_renamed_sync_field 'Sync.remote(book_id)' 'Sync.pull(book_id)'
run_case M13_renamed_report_field 'Report.position_of(chapters' 'Report.position2(chapters'
# M14/M15 专测书名根因（本轮）：回归 progress 章节名污染 / 绕过嫌疑判定
run_case M14_regress_progress_title \
  'local book_title, book_author, title_ok = resolve_book_title(book_id, chapters)' \
  'local book_title, book_author, title_ok = (rec and rec.title) or book_id, nil, nil'
run_case M15_no_suspect_guard \
  'and (m.title_ok == true or not Download.title_in_catalog(t, chapters)) then' \
  'and true then'
# M16/M17 专测 rt 懒抽 psvts（真机 NO-PSVTS 修复）：tick / 离章两条上报路径
run_case M16_tick_lazy_psvts_gone \
  '            if not sess.psvts then
                Download.ensure_session_psvts(book_id, sess)
            end' \
  '            if false then end'
run_case M17_exit_lazy_psvts_gone \
  'if (ret.reading_seconds or 0) > 0 and not sess.psvts then' \
  'if false then'
# M18/M19 专测 title_ok 确认位（同形书名免永久嫌疑）：resolve 忽视确认位 / 确认位断传
run_case M18_resolve_ignores_ok_flag \
  'and (m.title_ok == true or not Download.title_in_catalog(t, chapters)) then' \
  'and not Download.title_in_catalog(t, chapters) then'
run_case M19_ok_flag_dropped_at_save \
  'Download.save_manifest(book_id, book_title, chapters, book_author, title_ok)' \
  'Download.save_manifest(book_id, book_title, chapters, book_author)'
# M20/M22 专测设置账号项失效态翻位（真机 11-28 实证：只看 has_login 离线态仍叫人退出）
run_case M20_label_ignores_expired \
  'return Api.has_login() and Auth.status() ~= "离线·登录失效"' \
  'return Api.has_login()'
run_case M22_action_ignores_expired \
  'if Api.has_login() and Auth.status() ~= "离线·登录失效" then' \
  'if Api.has_login() then'
run_case M23_book_opts_dropped \
  '{ on_tick = on_tick, book_before = book_pos.before, book_total = book_pos.total })' \
  '{ on_tick = on_tick })'
# M24/M25 专测书架 50 本分页（用户口径 2026-11-28 推翻 10 本极简）——shelf.lua 变异
run_case M26_loading_hint_gone \
  'loading_hint(ch.title)' \
  '-- loading_hint(ch.title)'
run_case_in shelf.lua shelf_ui_test.lua M24_shelf_trim_10 \
  'local MAX_ITEMS = 50' \
  'local MAX_ITEMS = 10'
run_case_in shelf.lua shelf_ui_test.lua M25_shelf_no_paging \
  'local page = math.floor((sel - 1) / PAGE_ROWS)' \
  'local page = 0'
# M27/M28 专测 KUAL 菜单合并（写坏 = KOReader 入口消失，别人的入口不可再生）
run_case_in lib/kual_menu.lua kual_menu_test.lua M27_top_removal_off \
  'if menu.items[i].name == M.APP_NAME or menu.items[i].name == M.WEREAD_ONLY_NAME then' \
  'if false then'
run_case_in lib/kual_menu.lua kual_menu_test.lua M27b_sub_removal_off \
  'if top.items[i].name == M.APP_NAME or top.items[i].name == M.WEREAD_ONLY_NAME then' \
  'if false then'
run_case_in lib/kual_menu.lua kual_menu_test.lua M28_bad_menu_accepted \
  'if type(menu) ~= "table" or type(menu.items) ~= "table" then' \
  'if type(menu) == "table" and type(menu.items) ~= "table" then'
run_case_in lib/kual_menu.lua kual_menu_test.lua M29_app_item_dropped \
  'table.insert(menu.items, 1, M.APP_ITEM)' \
  'if false then end'
run_case_in lib/kual_menu.lua kual_menu_test.lua M30_app_stuck_in_submenu \
  'table.insert(top.items, 1, M.WEREAD_ONLY_ITEM)' \
  'table.insert(top.items, 1, M.WEREAD_ONLY_ITEM) table.insert(top.items, 2, M.APP_ITEM)'

cmp -s /tmp/menu.orig src/lua/menu.lua && cmp -s /tmp/shelf.orig src/lua/shelf.lua \
  && echo "RESTORE-OK  tree identical to backup" >> "$MUT" || echo "RESTORE-MISMATCH" >> "$MUT"
