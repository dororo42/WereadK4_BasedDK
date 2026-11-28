#!/usr/bin/env bash
# deploy-kual.sh — 部署 KUAL 启动器三件到 /mnt/us/weread/（menu.json 绝对路径处）。
# 不改 menu.json/config.xml（isword 遗留定义原样保留，只补齐断链脚本）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# 设备地址属本机部署环境，不入库（与 deploy-weread.sh 同配方）：环境变量优先，
# 其次 tools/k4-env.local.sh。这里曾写死内网 IP 当默认值——公开仓库里不该有它。
if [ -z "${K4_HOST:-}" ] && [ -f "$ROOT/tools/k4-env.local.sh" ]; then
    . "$ROOT/tools/k4-env.local.sh"
fi
: "${K4_HOST:?需要 K4_HOST —— cp tools/k4-env.example.sh tools/k4-env.local.sh 并填设备地址}"
K4_PORT="${K4_PORT:-2222}"

# setsid-mini：Kindlet stop 等满进程组（121s 实证），body 必须经它转新会话——
# 每次部署时重编（build/ 不入库，源码 tools/setsid.c + Makefile 目标可复现）。
make -C "$ROOT" setsid >/dev/null
scp -P "$K4_PORT" -q "$ROOT/build/setsid" "$K4_HOST:/mnt/us/weread/setsid.new"

for f in start.sh diagnose.sh recover.sh merge-menu.lua k4weread.sh; do
    scp -P "$K4_PORT" -q "$ROOT/kual/bin/$f" "$K4_HOST:/mnt/us/weread/$f.new"
done
ssh -p "$K4_PORT" "$K4_HOST" '
    for f in start.sh diagnose.sh recover.sh; do
        mv "/mnt/us/weread/$f.new" "/mnt/us/weread/$f"
        chmod 755 "/mnt/us/weread/$f"
    done
    mv /mnt/us/weread/merge-menu.lua.new /mnt/us/weread/merge-menu.lua
    mv /mnt/us/weread/k4weread.sh.new /mnt/us/weread/k4weread.sh
    chmod 755 /mnt/us/weread/k4weread.sh
    mv /mnt/us/weread/setsid.new /mnt/us/weread/setsid
    chmod 755 /mnt/us/weread/setsid
    # KUAL 菜单迁移（用户口径 2026-11-28 澄清版）：k4weread 扩展的「Start weread
    # only」移进 KOReader 子菜单（k4weread.sh 收编到 /mnt/us/weread/，绝对路径
    # 指向），k4weread 顶层与 weread（isword 遗留独立入口）删除——merge-menu.lua
    # 用设备端 Json 库改写 koreader/menu.json，KOReader 自身条目不动
    rm -rf /mnt/us/extensions/k4weread /mnt/us/extensions/weread
    /mnt/us/weread/weread-dyn /mnt/us/weread/merge-menu.lua
    echo "kual scripts deployed:"
    ls -la /mnt/us/weread/*.sh /mnt/us/weread/setsid /mnt/us/weread/merge-menu.lua'
