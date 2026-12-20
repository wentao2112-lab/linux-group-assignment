#!/usr/bin/env bash
# 高去重 URL 回归：40,000 个不同路径，验证不会因 head 提前关闭管道而 exit 141
# 用法: bash tests/script-b/verify_highcard.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT" || exit 1
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

python3 - "$T/big.log" <<'PY'
import sys
with open(sys.argv[1], "w", encoding="utf-8") as out:
    for i in range(1, 40001):
        ip = "10.0.%d.%d" % (i % 200 // 256, i % 200)
        status = 503 if i % 4 == 0 else 200
        out.write('{ip} - - [25/Nov/2024:{h:02d}:00:00 +0800] "GET /p/{i} HTTP/1.1" {s} 100 "-" "curl/8.0"\n'.format(
            ip=ip, h=i % 24, i=i, s=status))
PY

bash ./analyze.sh --log "$T/big.log" --top 10 --out "$T/out" >/dev/null
rc=$?
echo "退出码: $rc (期望 0，不能是 141)"
val() { awk -F',' -v k="$1" 'NR > 1 && $1 == k { v = $2; gsub(/\r/, "", v); print v; exit }' "$T/out/summary.csv"; }
echo "total=$(val total) unique_ips=$(val unique_ips) 5xx=$(val 5xx) TOP行数=$(grep -c '^top_[0-9]*_url' "$T/out/summary.csv")"
[ "$rc" -eq 0 ] && [ "$(val total)" = 40000 ] && [ "$(val unique_ips)" = 200 ] && [ "$(val 5xx)" = 10000 ]
