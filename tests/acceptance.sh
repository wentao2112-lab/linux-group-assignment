#!/usr/bin/env bash
# Ubuntu 演练专用。拒绝复用现有实例或数据卷。保留新克隆与运行容器供检查。
set -Eeuo pipefail
usage() { echo '用法: bash tests/acceptance.sh --demo [--offline]（会停启新建的演示 Web）'; }
if [[ ${1:-} == --help ]]; then usage; exit 0; fi
[[ ${1:-} == --demo && ( $# == 1 || ( $# == 2 && $2 == --offline ) ) ]] || { usage >&2; exit 2; }
cd "$(dirname "$0")/.."
unset COMPOSE_FILE COMPOSE_PROJECT_NAME DEPLOY_SERVICES HEALTH_SERVICES ACCESS_HOST ACCESS_PORT LOG_PATH REPORT_DIR ANALYZE_SCRIPT CHECK_SCRIPT TOP_N
for c in docker git awk gzip curl free sha256sum; do command -v "$c" >/dev/null || { echo "缺少 $c"; exit 1; }; done
docker info >/dev/null
docker compose version
names=$(docker ps -a --format '{{.Names}}')
volumes=$(docker volume ls -q)
networks=$(docker network ls --format '{{.Name}}')
if grep -Ex 'logops-web|logops-db|logops_db_data|logops_net' <<< "$names
$volumes
$networks"; then
    echo '检测到已有资源，停止演练。请用干净的演示虚拟机。' >&2
    exit 1
fi
root=$(mktemp -d "$HOME/logops-test.XXXXXXXX")
echo "演练目录 $root/logops"
restore=0
finish() {
    if (( restore )); then docker compose up -d --no-build --pull never --wait web || echo '请手动恢复 web' >&2; fi
}
trap finish EXIT
trap 'echo "FAIL 行号 $LINENO" >&2' ERR
pass() { echo "PASS $*"; }
SECONDS=0
git clone --quiet --no-local --single-branch . "$root/logops"
cd "$root/logops"
git rev-parse HEAD
test -z "$(git status --porcelain)"
for f in init.sh analyze.sh deploy.sh check.sh backup.sh; do test -x "$f"; done
grep -F './deploy.sh' README.md >/dev/null
pass '01 干净克隆、权限和说明'
./init.sh
sha256sum .env > "$root/env.sha"
./init.sh | grep -F '已存在，跳过'
sha256sum -c "$root/env.sha"
docker compose config -q
pass '02 初始化幂等'
mkdir "$root/path"
ln -s "$(command -v bash)" "$root/path/bash"
ln -s "$(command -v dirname)" "$root/path/dirname"
rc=0
PATH="$root/path" bash init.sh > "$root/missing" 2>&1 || rc=$?
test "$rc" = 1
grep -F '缺少依赖: Docker' "$root/missing"
pass '03 隔离 PATH 缺少 Docker'
./analyze.sh --help >/dev/null
rc=0
./analyze.sh > "$root/usage" 2>&1 || rc=$?
test "$rc" = 2
grep '用法' "$root/usage"
pass '04 帮助与缺参'
gzip -dc tests/fixtures/access.log.gz > data/logs/access.log
./deploy.sh "${@:2}"
base="http://127.0.0.1:$(awk -F= '$1=="ACCESS_PORT"{print $2}' .env)"
curl -fsS "$base/dashboard/" >/dev/null
curl -fsS "$base/report/summary.json" | cmp - out/summary.json
elapsed=$SECONDS
log=data/logs/access.log
grep -Fx "total,$(awk 'END{print NR}' "$log")" out/summary.csv
grep -Fx "unique_ips,$(awk '{print $1}' "$log" | sort -u | awk 'END{print NR}')" out/summary.csv
grep -Fx "5xx,$(awk '$9>=500 && $9<600{n++} END{print n+0}' "$log")" out/summary.csv
pass '05 三项独立核算'
for key in '总请求数' '独立 IP 数' 'TOP 10 URL' '状态码分布' '5xx 明细' '按小时请求趋势'; do grep -F "$key" out/report.md >/dev/null; done
awk -F, 'NF!=2{exit 1} END{if(NR!=56)exit 1}' out/summary.csv
pass '06 六类指标和 CSV 结构（Excel 打开另验）'
docker images logops-web
bytes=$(docker image inspect -f '{{.Size}}' "$(docker inspect -f '{{.Image}}' logops-web)")
test "$bytes" -lt 300000000
curl -fsS "$base/healthz" | grep -Fx ok
pass '07 镜像大小和 HTTP'
docker compose exec -T web whoami | grep -Fx nginx
pass '08 非 root'
healthy() {
    docker compose ps
    for svc in web db; do docker inspect -f '{{.State.Health.Status}}' "logops-$svc" | grep -Fx healthy; done
}
healthy
pass '09 两服务健康'
docker inspect -f '{{range .Mounts}}{{println .Type .Source .Destination .RW}}{{end}}' logops-web logops-db
test "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/mysql"}}{{.Name}}{{end}}{{end}}' logops-db)" = logops_db_data
for pair in 'data/logs /var/log/nginx' 'out /usr/share/nginx/html/report'; do
    docker inspect -f '{{range .Mounts}}{{println .Source .Destination .RW}}{{end}}' logops-web | grep -Fx "$PWD/$pair false"
done
sha256sum "$log" out/{summary.csv,report.md,summary.json,report-snapshot.html} > "$root/data.sha"
docker compose restart web
docker compose up -d --no-build --pull never --wait
sha256sum -c "$root/data.sha"
curl -fsS "$base/report/summary.json" | cmp - out/summary.json
pass '10 挂载与重启后五份文件'
./check.sh
restore=1
docker stop logops-web
rc=0
./check.sh || rc=$?
test "$rc" = 1
grep -F 'web 容器' alert.log
docker compose up -d --no-build --pull never --wait
restore=0
./check.sh
pass '11 停服告警与恢复'
echo "从本地克隆到页面和数据可用共 ${elapsed}s，部署模式 ${2:-build}。请另记镜像缓存条件。"
test "$elapsed" -le 600
pass '12 十分钟内可访问'
echo "人工确认 Excel、讲解和应答。演练目录 $PWD 保留，服务仍在运行。"
