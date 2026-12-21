#!/usr/bin/env bash
# 现场只读翻阅当前分支，显示真实行号，不启动、不停止服务。
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo '用法: ./scripts/week.sh 1|2|3|4  （只读展示源码）'; }
[[ $# == 1 ]] || { usage >&2; exit 2; }
show() {
    printf '\n===== %s  L%s–L%s =====\n' "$1" "$2" "$3"
    nl -ba "$1" | sed -n "${2},${3}p"
}
case "$1" in
  1) show init.sh 42 69; show init.sh 115 122; show scripts/gen-sample-logs.sh 27 33; tail -n 8 README.md ;;
  2) show analyze.sh 111 159; show Dockerfile 75 88; show docker/healthcheck.sh 24 35 ;;
  3) show compose.yml 41 49; show compose.yml 64 75; show compose.yml 115 129
     show deploy.sh 291 310; show deploy.sh 339 356; show check.sh 46 57; show check.sh 70 89; cat conf/check.cron ;;
  4) show deploy.sh 205 222; show deploy.sh 247 280; tail -n 24 tests/acceptance.sh; git log -6 --oneline ;;
  --help|-h) usage ;;
  *) usage >&2; exit 2 ;;
esac
