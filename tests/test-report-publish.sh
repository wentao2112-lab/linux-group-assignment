#!/usr/bin/env bash
# 无需 Docker。仅替代容器命令，运行仓库实际的分析和发布逻辑。
set -euo pipefail
if [[ ${1:-} == --help ]]; then echo '用法: bash tests/test-report-publish.sh'; exit 0; fi
# 避免调用方的部署参数指向仓库外部。
unset COMPOSE_FILE ANALYZE_SCRIPT LOG_PATH REPORT_DIR ACCESS_PORT TOP_N DEPLOY_SERVICES HEALTH_SERVICES
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
cp "$root"/{init.sh,deploy.sh,analyze.sh,compose.yml,.env.example} .
mkdir bin
cat >bin/docker <<'EOF'
#!/bin/bash
case "$*" in
  'compose version --short') echo 2.29.0 ;;
  info|*' build '*|*' up '*) ;;
  *' ps -aq'*) echo test-id ;;
  'inspect --format {{.Id}} '*) echo test-id ;;
  'inspect --format {{.State.Running}} '*) echo true ;;
  'inspect --format {{.State.Status}}'*) echo 'running|healthy' ;;
  *) echo "未知测试命令 $*" >&2; exit 1 ;;
esac
EOF
chmod +x bin/docker
export PATH="$tmp/bin:/usr/bin:/bin"
export COMPOSE_PROJECT_NAME=report-permissions-test
umask 077
bash init.sh
[[ $(stat -c %a .env) == 600 ]]
files=(report.md summary.csv summary.json report-snapshot.html)
for n in 2 5; do
    awk -v n="$n" 'BEGIN {for(i=1;i<=n;i++) print "127.0.0.1 - - [01/Dec/2026:12:00:00 +0800] \"GET / HTTP/1.1\" 200 100 \"-\" \"demo\""}' >data/logs/access.log
    bash deploy.sh
    grep -E '"total":' out/summary.json
    grep -Eq '"total":[[:space:]]*'"$n"',' out/summary.json
done
mkdir previous
for file in "${files[@]}"; do cp "out/$file" previous/; done
echo 'exit 41' > fail.sh
rc=0
ANALYZE_SCRIPT=fail.sh bash deploy.sh || rc=$?
[[ $rc == 1 ]]
for file in "${files[@]}"; do
    cmp "previous/$file" "out/$file"
    echo "$file unchanged"
done
stat -c '%a %n' out out/* .env
[[ -x out && $(stat -c %a out) == 755 ]]
for file in "${files[@]}"; do [[ $(stat -c %a "out/$file") == 644 ]]; done
