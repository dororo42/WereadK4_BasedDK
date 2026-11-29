#!/bin/bash
# 变异测试：download.lua / lib/downloaded.lua 本轮新逻辑（书名分界/嫌疑自愈/跨章续读）。
# download.lua 变异 → download_list_test；downloaded.lua 变异 → downloaded_test + menu_ui_test。
# 这两套不能直接跑（无 package.path，教训在册）→ LUA_PATH 注入；变异前先跑未变异基线，
# 基线不过=环境坏，全部作废重跑。输出全部落文件，绝不用 | head（SIGPIPE 打断过还原）。
set -u
cd "$(cd "$(dirname "$0")/.." && pwd)"
cp src/lua/download.lua /tmp/mutdl.download.orig
cp src/lua/lib/downloaded.lua /tmp/mutdl.downloaded.orig
restore() {
  cp /tmp/mutdl.download.orig src/lua/download.lua
  cp /tmp/mutdl.downloaded.orig src/lua/lib/downloaded.lua
}
trap restore EXIT

LUAENV=(env LUA_PATH='src/lua/lib/?.lua;src/lua/?.lua;;')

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

run_suite() {  # testspace → 退出码，输出进 $LOG
  local testspace="$1"
  case "$testspace" in
    dl) "${LUAENV[@]}" timeout 120 lua5.1 tests/download_list_test.lua > "$LOG" 2>&1 ;;
    dn) "${LUAENV[@]}" timeout 120 lua5.1 tests/downloaded_test.lua   > "$LOG" 2>&1 ;;
    ui) "${LUAENV[@]}" timeout 120 lua5.1 tests/menu_ui_test.lua      > "$LOG" 2>&1 ;;
  esac
}

MUT=/tmp/mut_dl_out.txt
LOG=/tmp/mut_dl_run.txt
: > "$MUT"

# 基线自检：未变异三套必须全绿，否则环境坏，结果不可信
BASE_OK=1
for sp in dl dn ui; do
  run_suite "$sp"
  if [ $? -ne 0 ]; then
    echo "BASELINE-FAIL testspace=$sp（未变异基线不过，环境坏）" >> "$MUT"
    head -5 "$LOG" >> "$MUT"
    BASE_OK=0
  fi
done

if [ "$BASE_OK" -eq 1 ]; then
  # name file testspace old new
  run_case() {
    local name="$1" file="$2" testspace="$3" old="$4" new="$5"
    restore
    if ! out=$(py "$old" "$new" "src/lua/$file"); then
      echo "$name: PATCH-FAIL $out" >> "$MUT"
      return
    fi
    run_suite "$testspace"
    local rc=$?
    local res first
    res=$(grep -c "^FAIL download_list\|^FAIL downloaded_test\|^FAIL menu_ui\|^RUN-FAIL" "$LOG")
    first=$(grep "^FAIL download_list\|^FAIL downloaded_test\|^FAIL menu_ui\|^RUN-FAIL\|error" "$LOG" | head -1 | cut -c1-110)
    if [ "$rc" -eq 124 ]; then
      echo "$name: KILLED (timeout=suite hang) :: ${first:-no output}" >> "$MUT"
    elif [ "$rc" -ne 0 ] || [ "${res:-0}" -gt 0 ]; then
      echo "$name: KILLED (rc=$rc fails=$res) :: $first" >> "$MUT"
    else
      echo "$name: *** SURVIVED ***" >> "$MUT"
    fi
    restore
  }

  # ---- download.lua：章名/书名分界 + 嫌疑打标 + author 落盘 ----
  run_case X1_catalog_judge_blind download.lua dl \
    'if tostring(ch.title or "") == t then return true end' \
    'if false then return true end'
  run_case X2_suspect_flag_off download.lua dl \
    $'title_suspect = (m and m.title_ok ~= true\n                        and Download.title_in_catalog(m.title, m.chapters)) or false' \
    'title_suspect = false'
  run_case X3_author_dropped download.lua dl \
    'author = tostring(author or "")' \
    'author = ""'

  # ---- download.lua：rt 懒抽 psvts（真机 NO-PSVTS 修复）----
  run_case X10_ensure_psvts_never_fills download.lua dl \
    'function Download.ensure_session_psvts(book_id, sess)
    sess = sess or Download.new_session()
    return session_psvts(book_id, sess)
end' \
    'function Download.ensure_session_psvts(book_id, sess) end'
  run_case X11_ensure_psvts_retries download.lua dl \
    'if not sess.tried then' \
    'if sess.tried ~= "never-retry" then'
  # ---- download.lua / lib/downloaded.lua：title_ok 确认位（同形书名免永久嫌疑）----
  run_case X12_heal_drops_ok_flag lib/downloaded.lua dn \
    'Download.save_manifest(b.bookId, title, chapters, s.author, true)' \
    'Download.save_manifest(b.bookId, title, chapters, s.author)'
  run_case X13_ok_flag_not_saved download.lua dl \
    'if title_ok == true then out.title_ok = true end' \
    'if false then end'
  run_case X14_suspect_ignores_ok_flag download.lua dl \
    'and m.title_ok ~= true' \
    'and true'
  # ---- 图片标记覆盖核对（真机 3300116649：tar 成员名与正文标记不同源）----
  run_case X15_skip_remote_fallback download.lua dl \
    'if dir and not asset_covers_markers(dir, text) then' \
    'if false then'
  run_case X16_cover_never_satisfied download.lua dl \
    'if dir and not asset_covers_markers(dir, text) then' \
    'if dir then'
  # ---- 书目层单本删除（两段式：动作行 → 选书 → 确认）----
  run_case X17_del_one_wrong_target lib/downloaded.lua ui \
    'Download.delete_book(target.bookId)' \
    'Download.delete_book(all[1].bookId)'
  # ---- 全书页码（真值缓存 + 自校准估算 + 两路接线）----
  run_case X18_calibration_off download.lua dl \
    'wpp = math.max(50, wc / p)' \
    'wpp = BOOK_WPP_DEFAULT'
  run_case X19_before_lost download.lua dl \
    'then before = total end' \
    'then before = 0 end'
  run_case X20_record_corrupts download.lua dl \
    'cache.pages[tostring(chapter_idx)] = n' \
    'cache.pages[tostring(chapter_idx)] = n + 1'
  run_case X21_offline_opts_dropped lib/downloaded.lua ui \
    '{ book_before = book_pos.before, book_total = book_pos.total,
              quickmenu_off = true })' \
    ' })'
  # ---- 章列表 4 动作行 + Menu=回列表（用户口径 2026-11-29）----
  run_case X31_resume_action_dead lib/downloaded.lua ui \
    'if rpos then
                        DL._read_offline(ft_main, ft_small, book, chs, rpos,
                            (rec and rec.page) or 1)' \
    'if rpos then
                        if false then end'
  run_case X32_dl_full_capped lib/downloaded.lua ui \
    'Download.book(book_id, math.huge, 1,' \
    'Download.book(book_id, 5, 1,'
  run_case X33_quickmenu_leaks lib/downloaded.lua ui \
    'quickmenu_off = true })' \
    ' })'

  # ---- lib/downloaded.lua：自愈触发 + 自愈内容 + 跨章续读 ----
  run_case X4_suspect_not_healed lib/downloaded.lua dn \
    'or b.title_suspect then' \
    ' then'
  run_case X5_heal_drops_author lib/downloaded.lua dn \
    'Download.save_manifest(b.bookId, title, chapters, s.author, true)' \
    'Download.save_manifest(b.bookId, title, chapters, nil, true)'
  run_case X6_next_never_advances lib/downloaded.lua ui \
    'pos = pos + 1' \
    'pos = pos + 2'
  run_case X7_no_prev_negative lib/downloaded.lua ui \
    'page = -1' \
    'page = 1'
  run_case X8_boundary_toast_gone lib/downloaded.lua ui \
    'if pos >= #chs then' \
    'if false then'
  run_case X9_progress_wrong_idx lib/downloaded.lua ui \
    'Progress.set(book.bookId, c.chapterIdx, ret.page, c.title,
            ret.total_pages)' \
    'Progress.set(book.bookId, -1, ret.page, c.title,
            ret.total_pages)'
fi

cmp -s /tmp/mutdl.download.orig src/lua/download.lua \
  && cmp -s /tmp/mutdl.downloaded.orig src/lua/lib/downloaded.lua \
  && echo "RESTORE-OK  tree identical to backups" >> "$MUT" \
  || echo "RESTORE-MISMATCH" >> "$MUT"
