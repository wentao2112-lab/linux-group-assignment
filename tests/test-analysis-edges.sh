#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${1:-} == --help ]]; then echo '用法: bash tests/test-analysis-edges.sh'; exit 0; fi
(( $# == 0 )) || { echo '用法: bash tests/test-analysis-edges.sh' >&2; exit 2; }
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
run() { bash analyze.sh --log "$tmp/$1" --out "$tmp/out"; }
csv="$tmp/out/summary.csv"
: > "$tmp/empty"
run empty
grep -Fx 'peak_hour,' "$csv"
grep -F '"peak_hour": ""' "$tmp/out/summary.json"
cat > "$tmp/mixed" <<'LOG'
10.0.0.1 - - [01/Dec/2026:20:15:00 +0800] "GET /z HTTP/1.1" 500 7
broken
10.0.0.1 - - [01/Dec/2026:08:15:00 +0800] "GET /a HTTP/1.1" 200 7
10.0.0.2 - - [01/Dec/2026:25:15:00 +0800] "GET /z HTTP/1.1" 500 7
10.0.0.3 - - [01/Dec/2026:08:15:00 +0800] "GET /z HTTP/1.1" 5xx 7
LOG
run mixed
for row in total,2 unique_ips,1 5xx,1 peak_hour,08 top_1_url,/a; do grep -Fx "$row" "$csv"; done
cp "$csv" "$tmp/expected"
gzip -c "$tmp/mixed" > "$tmp/mixed.gz"
run mixed.gz
cmp "$csv" "$tmp/expected"
echo broken > "$tmp/bad"
rc=0
run bad || rc=$?
[[ $rc == 1 ]]
cmp "$csv" "$tmp/expected"
rc=0
bash analyze.sh --log --top 5 >/dev/null || rc=$?
[[ $rc == 2 ]]
echo 'PASS: 空输入、并列峰值、URL 同频、坏行、gzip、全坏保护及缺参'
