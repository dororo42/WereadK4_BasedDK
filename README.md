# WereadK4_BasedDK

微信读书 K4 原生客户端（路线 E：多看 Duokan 架构模式自研，非 KOReader 插件）。

在 Kindle 4 上运行独立微信读书客户端：菜单式+五向键交互（非触摸），与原生系统
（及 KOReader、多看，若安装）并存，经 KUAL 启动。

## 功能快照（2026-11-28，v0.3.0-beta）

- **书架**：最近阅读 50 本 · 每屏 10 行分页（左右键翻页），readUpdateTime 降序
- **在线阅读**：目录/快捷菜单/跨章续读/进度云同步（判异后跳转），章节按需下载
- **已下载**：整本/后 5 章批量下载（断点续传幂等）；书目→章两级浏览；单本删除
  （两段式确认）；**离线跨章续读**（只在已下载章内推进，边界如实提示）
- **页码**：页脚全书口径（已读章真实页数缓存 + 未读章字数估算自校准），标题居左、
  页码右下
- **图片**：正文插图双通道（gateway tar + 按源 URL 远端补齐），高度钳制防遮挡
- **epub 导出**：整本导出到 /mnt/us/weread/export/（USB 可见），双 TOC + dc:creator
- **阅读时长上报**：离章分片连发（≤30s×4），缓存阅读也计入 App 时长
- **设置**：字号 8 档/行距/边距/字体（真机可换 TTF）/云端进度开关/账号（退出·扫码
  重登录同位翻转）/检查连接/运行状态
- **登录态**：wr_rt 免扫码续期（600s 冷却），会话失效自动提示扫码，绝不自动出码

## KUAL 菜单布局

```
KUAL
├── Start WeRead (BasedDK)        ← 本仓 weread-dyn 原生客户端（顶层第 1 位）
└── KOReader
    ├── Start weread only         ← KOReader weread_K4 插件 weread-only 模式
    └── Start KOReader / Tools …  ← KOReader 自身条目（原样不动）
```

「Start WeRead (BasedDK)」由 deploy 脚本幂等合并进 KOReader 扩展的 menu.json
（koreader 升级重写该文件后重跑 deploy 即自动补回）。

## 构建与部署

公开仓库只含源码与文档；构建还依赖两类**不入库**的本机资产：

- 交叉工具链 `~/x-tools/arm-kindle5-linux-gnueabi`（可用 `make CROSS=<前缀>` 覆盖）。
- `vendor/`：LuaJIT 2.1（armel 静态，`-DLUAJIT_DISABLE_JIT`）、FreeType 2.13.2 自编静态库、
  多看固件的 `libcurl.so.4.3.0` 与 `wqy-microhei.ttc`（来源与版本标注见 `docs/duokan-firmware-inventory.md`）。
- 动态变体 `weread-dyn` 另需 `~/k4-sysroot`（设备 glibc 2.12.1 基线）。

不需要设备的门禁：`make host-selftest`（C 层量化/输入自测）、`make host-lua-test`
（27 套 Lua 单测）、变异测试 `tools/mut-menu.sh` + `tools/mut-dl-batch.sh`（47+ 例）。
交叉编译：`make weread`（静态）/ `make weread-dyn`（动态，K4 实际运行版）/
`make setsid`（KUAL 会话逃逸 helper，2.9MB 静态）。

部署前先提供设备地址（本机 only，不入库）：

```bash
cp tools/k4-env.example.sh tools/k4-env.local.sh   # 填 K4_HOST=root@<设备地址>
tools/deploy-weread.sh                             # lua+二进制部署 + SMOKE 像素自检（部署后自动重启 app）
tools/deploy-kual.sh                               # KUAL 集成：setsid/启动器/菜单合并（删旧独立入口）
tools/deploy-weread.sh --interactive               # 五向键交互验收
```

设备侧数据面验收脚本（无 UI，退出码非 0 即失败）：`lua/download_smoke.lua`、
`lua/dk3_smoke.lua`、`lua/renew_smoke.lua`（免扫码续期）、`lua/read_report_smoke.lua`
（阅读上报，零位移 + 回读对账）。`lua/report_calib.lua` 是只读标定件（不写服务端）。
键位约定见 `docs/keymap-k4.md`。

## 安装包（Release）

GitHub Releases 提供 tar.gz 安装包（二进制 + lua + KUAL 脚本 + 字体/CA 证书 +
NOTICE 来源标注 + INSTALL 安装说明），可直接解包到 `/mnt/us/weread/` 使用，
适合不想搭交叉工具链的设备直装。构建细节仍以上述源码路径为准。

## 文档

- `docs/duokan-k4-driver-architecture.md`：底层驱动与多看架构依据
- `docs/duokan-firmware-inventory.md`：多看固件资产清单与来源标注
- `docs/keymap-k4.md`：五向键位约定
- `docs/REAL_DEVICE_TEST.md`：真机测试记录
