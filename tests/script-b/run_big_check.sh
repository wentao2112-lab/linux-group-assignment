#!/usr/bin/env bash
# 10 万行样例日志验证（生成 -> 分析 -> 独立实现交叉校验）
set -euo pipefail
cd "$(dirname "$0")/../.." || exit 1
PY="${PY:-python3}"
command -v "$PY" >/dev/null || { echo "请安装 Python 3 或设置 PY" >&2; exit 1; }
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
"$PY" tests/script-b/gen_sample_log.py 100000 "$TMP/big.log" || exit 1
echo "== 分析 10 万行 =="
start=$(date +%s)
bash analyze.sh --log "$TMP/big.log" --top 10 --out "$TMP/out" || exit 1
echo "耗时: $(( $(date +%s) - start )) 秒"
echo
echo "== 独立 Python 实现交叉校验 =="
"$PY" tests/script-b/verify_metrics.py "$TMP/big.log" "$TMP/out/summary.csv" 10 || exit 1
echo
echo "== 产物大小 =="
wc -c "$TMP/out/report.md" "$TMP/out/summary.csv" "$TMP/out/summary.json" "$TMP/out/report-snapshot.html"
echo
echo "== report.md 前 14 行 =="
head -14 "$TMP/out/report.md"
