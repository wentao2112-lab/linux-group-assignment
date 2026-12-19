#!/bin/sh
# =============================================================================
# logops 容器健康检查（被 Dockerfile HEALTHCHECK 与 compose healthcheck 复用）
#
# 检查两件事：
#   1. /healthz         → nginx 进程活着、配置已加载、能接受 TCP 并返回 200
#   2. /dashboard/      → 只读挂载的看板资源真的挂上了（挂载失败时容器不该报 healthy）
#
# 为什么用 wget 不用 curl：
#   nginx:alpine 已自带 busybox 的 wget，零额外依赖、零额外镜像体积；
#   curl 需要 apk 安装（+3MB 且构建期依赖网络），而探针只需要「能发一个 GET 并看退出码」。
#
# 退出码：0 健康；1 不健康（内容会出现在 docker inspect 的 .State.Health.Log 里）
# =============================================================================
set -eu

PORT="${HEALTHCHECK_PORT:-8080}"
BASE="http://127.0.0.1:${PORT}"

fail() {
    printf 'unhealthy: %s\n' "$*"
    exit 1
}

# -q 静默、-O 丢弃正文；-T 1 秒/次。
# 两个探针顺序执行，最坏 2s，必须小于 compose 的 timeout: 3s ——
# 否则 Docker 先杀进程，printf 出来的失败原因永远进不了 .State.Health.Log。
probe() {
    wget -q -T 1 -O /dev/null "$1" 2>/dev/null
}

command -v wget >/dev/null 2>&1 || fail "镜像内找不到 wget，无法执行探针"

probe "${BASE}/healthz"    || fail "${BASE}/healthz 无响应"
probe "${BASE}/dashboard/" || fail "${BASE}/dashboard/ 不可访问（检查 dashboard 挂载与 index.html）"

printf 'healthy: %s/healthz 与 /dashboard/ 均可访问\n' "$BASE"
