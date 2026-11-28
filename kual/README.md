# kual/ — KUAL 集成（DK-4）

## 菜单布局（用户口径 2026-11-28 澄清版）

KUAL 顶层无微信读书相关入口：k4weread 扩展的「Start weread only」移进 **KOReader
扩展的子菜单**（/mnt/us/extensions/koreader/menu.json，幂等合并——koreader 升级
重写该文件后重跑 deploy-kual.sh 即自动补回）；k4weread 顶层项与 weread（isword
遗留独立入口）删除。

「Start weread only」= KOReader weread_K4 插件的 weread-only 模式：k4weread.sh
start 先 touch /mnt/us/k4weread/launch.flag 再 exec koreader.sh --kual，插件初始化
消费 flag 直接开书架。脚本本体收编至 /mnt/us/weread/k4weread.sh（repo kual/bin/
随 deploy 推送），菜单项绝对路径指向。**标签保持 ASCII**（KDK-1.0 中文标签渲染
未验证，k4weread.sh 头注释明示）。合并逻辑 = lib/kual_menu.lua（纯函数，
tests/kual_menu_test.lua 钉幂等/不碰别人条目/坏输入拒绝）；设备端 runner =
kual/bin/merge-menu.lua（weread-dyn 执行，用设备端 Json 库读写）。

## 启动器

- start.sh（v5）：body 经 setsid-mini（tools/setsid.c）转新会话——KUAL 的 Kindlet
  stop 等满整个进程组（真机 121s stop 实证），shell 后台逃不出组；不逃即退出时弹
  「发生错误，请联系 Kindle 支持」。详见 start.sh 头注释的 v2→v5 演进史。
- diagnose.sh / recover.sh：ssh 调用的诊断与恢复（不占 KUAL 菜单位）。
- merge-menu.lua：deploy-kual.sh 部署后自动执行一次。

## 部署

`tools/deploy-kual.sh`：重编推送 setsid + 四件脚本 + 删旧扩展目录 + 跑合并。
