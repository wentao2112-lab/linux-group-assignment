#!/usr/bin/env bash
# 生成 evidence/ 下的验收证据（UTF-8）
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
export PYTHONIOENCODING=utf-8
EV=tests/script-b/evidence
mkdir -p "$EV"

bash tests/script-b/verify.sh > "$EV/verify-sample.txt" 2>&1
echo "verify-sample.txt -> $(tail -1 "$EV/verify-sample.txt")"

bash tests/script-b/run_big_check.sh > "$EV/verify-100k.txt" 2>&1
echo "verify-100k.txt  -> $(grep -c 'OK' "$EV/verify-100k.txt" 2>/dev/null) 项 OK"

TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
bash analyze.sh --log tests/script-b/data/sample-access.log --top 3 --out "$TMP" >/dev/null 2>&1
cp "$TMP/report.md" "$EV/report-sample.md"
cp "$TMP/summary.csv" "$EV/summary-sample.csv"
cp "$TMP/report-snapshot.html" "$EV/report-snapshot-sample.html"
echo "三件产物已复制到 $EV"
