#!/usr/bin/env bash
# 隔离 Docker 命令，测试真脚本及命令行参数。不会接触实际容器。
set -euo pipefail
if [[ ${1:-} == --help ]]; then echo '用法: bash tests/test-demo.sh'; exit 0; fi
(( $# == 0 )) || { echo '用法: bash tests/test-demo.sh' >&2; exit 2; }
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp init.sh deploy.sh .env.example compose.yml analyze.sh "$tmp"
cp tests/script-b/data/sample-access.log "$tmp/in"
cd "$tmp"
unset COMPOSE_FILE ANALYZE_SCRIPT LOG_PATH REPORT_DIR ACCESS_PORT TOP_N DEPLOY_SERVICES HEALTH_SERVICES
mkdir bin
# 仅在子进程中模拟 command -v docker 未找到，保留其余依赖。
rc=0
bash -c '
  command() {
    if [[ "$*" == "-v docker" ]]; then return 1; fi
    builtin command "$@"
  }
  source ./init.sh
' > missing 2>&1 || rc=$?
cat missing
grep -qF '缺少依赖: Docker' missing
[[ $rc == 1 ]]
cat > bin/docker <<'DOCKER'
#!/usr/bin/env bash
echo "$*" >> calls
case "$*" in
 'compose version --short') echo 2.24.7 ;;
 info|*' build '*|*' up '*) ;;
 *' ps -aq'*) echo demo-id ;;
 'inspect --format {{.Id}} '*) echo demo-id ;;
 'inspect --format {{.State.Running}} '*) echo true ;;
 'inspect --format {{.State.Status}}'*) echo 'running|healthy' ;;
 *) echo "意外参数: $*" >&2; exit 1 ;;
esac
DOCKER
chmod +x bin/docker
export PATH="$tmp/bin:$PATH"
bash init.sh
cp .env first
bash init.sh | grep -F '已存在，跳过'
cmp first .env
cp in data/logs/access.log
bash deploy.sh --offline
grep -F 'up -d --no-recreate --no-build --pull never web db' calls
if grep -F ' build ' calls; then exit 1; fi
grep -Fx 'total,20' out/summary.csv
for f in summary.csv report.md summary.json report-snapshot.html; do [[ -s out/$f ]]; done
echo 'PASS: 缺 Docker、初始化幂等、离线参数和四文件发布（模拟 Docker）'
