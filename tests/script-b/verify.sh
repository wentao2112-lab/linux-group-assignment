#!/usr/bin/env bash
# M2 验收自测：六类指标、数据契约（summary.json / summary.csv）、确定性、参数与退出码
# 用法: bash tests/script-b/verify.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT" || exit 1

SAMPLE=tests/script-b/data/sample-access.log
PASS=0
FAIL=0
ok()  { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
bad() { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL+1)); }
expect() { if [[ "$2" == "$3" ]]; then ok "$1 = $3"; else bad "$1 期望 $2 实际 $3"; fi; }

OUT=$(mktemp -d)
OUT2=$(mktemp -d)
trap 'rm -rf "$OUT" "$OUT2" 2>/dev/null' EXIT

# 从两列 summary.csv 取值：key [文件]
csvval() {
  local key="$1" f="${2:-$OUT/summary.csv}"
  awk -F',' -v k="$key" 'NR > 1 && $1 == k { v = $2; gsub(/\r/, "", v); print v; exit }' "$f"
}

bash analyze.sh --log "$SAMPLE" --top 3 --out "$OUT" >/dev/null 2>&1 \
  || { echo "分析执行失败，终止"; exit 1; }

echo "== 1. 六类指标（期望值人工核算） =="
expect "总请求数"     20 "$(csvval total)"
expect "独立IP数"      5 "$(csvval unique_ips)"
expect "5xx 总数"      3 "$(csvval 5xx)"
expect "高峰小时"     09 "$(csvval peak_hour)"
expect "TOP1 URL"   /index.html "$(csvval top_1_url)"
expect "TOP1 次数"    10 "$(csvval top_1_count)"
expect "TOP2 URL"   /api/status "$(csvval top_2_url)"
expect "TOP3 次数"     2 "$(csvval top_3_count)"
expect "状态码 200"   14 "$(csvval status_200)"
expect "状态码 301"    1 "$(csvval status_301)"
expect "状态码 404"    2 "$(csvval status_404)"
expect "状态码 500"    2 "$(csvval status_500)"
expect "状态码 503"    1 "$(csvval status_503)"
expect "小时 09"       8 "$(csvval hour_09)"
expect "小时 13"       7 "$(csvval hour_13)"
expect "小时 22"       5 "$(csvval hour_22)"
expect "小时 03(无请求)" 0 "$(csvval hour_03)"

echo
echo "== 2. 数据契约：与 dashboard/app.js 对齐 =="
expect "CSV 表头为 metric,value" "metric,value" "$(head -n 1 "$OUT/summary.csv" | sed 's/^\xEF\xBB\xBF//')"
[[ -s "$OUT/summary.json" ]] && ok "summary.json 已生成" || bad "summary.json 缺失"
for kw in '"total": 20' '"unique_ips": 5' '"five_xx": 3' '"peak_hour": "09"' \
          '{"url": "/index.html", "count": 10}' '"hour": "09", "count": 8'; do
  if grep -qF "$kw" "$OUT/summary.json"; then ok "JSON 含 $kw"; else bad "JSON 缺 $kw"; fi
done

echo
echo "== 3. 重复运行结果一致（不含时间戳、不追加） =="
bash analyze.sh --log "$SAMPLE" --top 3 --out "$OUT2" >/dev/null 2>&1
for f in report.md summary.csv summary.json; do
  if diff -q "$OUT/$f" "$OUT2/$f" >/dev/null 2>&1; then ok "$f 两次运行完全一致"; else bad "$f 两次运行不一致"; fi
done
before=$(awk 'END{print NR}' "$OUT2/summary.csv")
bash analyze.sh --log "$SAMPLE" --top 3 --out "$OUT2" >/dev/null 2>&1
expect "重复写同一目录行数不变" "$before" "$(awk 'END{print NR}' "$OUT2/summary.csv")"

echo
echo "== 4. 离线快照与数据源一致 =="
cards=$(grep -o '<div class="v">[^<]*</div>' "$OUT/report-snapshot.html" 2>/dev/null | sed 's/<[^>]*>//g' | awk '{ printf "%s%s", (NR > 1 ? "|" : ""), $0 }')
want="$(csvval total)|$(csvval unique_ips)|$(csvval 5xx)|09时(8次)"
expect "快照卡片数值" "$want" "$cards"

echo
echo "== 5. 参数、退出码与异常输入 =="
run() { bash analyze.sh "$@" >/dev/null 2>&1; echo $?; }
expect "--help 退出码"          0 "$(run --help)"
expect "缺 --log 退出码"        2 "$(run)"
expect "未知参数 退出码"        2 "$(run --bogus)"
expect "--top 非法 退出码"      2 "$(run --log $SAMPLE --top 0)"
expect "日志不存在 退出码"      1 "$(run --log /nonexistent.log --top 3 --out $OUT2)"
expect "输出目录不可写 退出码"  1 "$(run --log $SAMPLE --top 3 --out /proc/nope)"

echo
echo "== 6. 无 5xx 的日志仍能出报表 =="
grep -v ' 5[0-9][0-9] ' "$SAMPLE" > "$OUT/clean.log"
expect "无 5xx 日志 退出码" 0 "$(run --log "$OUT/clean.log" --top 3 --out "$OUT2")"
expect "无 5xx 日志 5xx 计数" 0 "$(csvval 5xx "$OUT2/summary.csv")"
grep -q '没有 5xx' "$OUT2/report.md" && ok "无 5xx 时报告给出明确说明" || bad "无 5xx 时报告缺少说明"
grep -qF '"five_xx": 0' "$OUT2/summary.json" && ok "无 5xx 时 JSON 中 five_xx 为 0" || bad "JSON 中 five_xx 不为 0"

echo
echo "== 7. 空日志：不得谎报高峰小时 =="
: > "$OUT/empty.log"
expect "空日志 退出码" 0 "$(run --log "$OUT/empty.log" --out "$OUT/empty")"
expect "空日志 total" 0 "$(csvval total "$OUT/empty/summary.csv")"
expect "空日志 unique_ips" 0 "$(csvval unique_ips "$OUT/empty/summary.csv")"
expect "空日志 5xx" 0 "$(csvval 5xx "$OUT/empty/summary.csv")"
expect "空日志 CSV peak_hour 为空" "" "$(csvval peak_hour "$OUT/empty/summary.csv")"
grep -qF '"peak_hour": ""' "$OUT/empty/summary.json" && ok "空日志 JSON peak_hour 为空" || bad "空日志 JSON peak_hour 不为空"
grep -q '访问高峰时段 | — |' "$OUT/empty/report.md" && ok "空日志 report 高峰显示 —" || bad "空日志 report 高峰未显示 —"
ec=$(grep -o '<div class="v">[^<]*</div>' "$OUT/empty/report-snapshot.html" 2>/dev/null | sed 's/<[^>]*>//g' | awk '{ printf "%s%s", (NR > 1 ? "|" : ""), $0 }')
expect "空日志 快照卡片" "0|0|0|—" "$ec"
grep -q '"hour": "00", "count": 0' "$OUT/empty/summary.json" && ok "空日志 仍保留 24 小时趋势" || bad "空日志 缺少 24 小时趋势"

echo
echo "== 8. 仅一条 00 点请求：高峰必须是 00 时 =="
printf '10.9.9.9 - - [01/Dec/2026:00:00:00 +0800] "GET /only HTTP/1.1" 200 12 "-" "curl/8.0"\n' > "$OUT/one.log"
expect "单条 00 点 退出码" 0 "$(run --log "$OUT/one.log" --out "$OUT/one")"
expect "单条 00 点 peak_hour" "00" "$(csvval peak_hour "$OUT/one/summary.csv")"
grep -q '访问高峰时段 | 00时(1次) |' "$OUT/one/report.md" && ok "单条 00 点 report 显示 00时(1次)" || bad "单条 00 点 report 高峰不对"
grep -qF '"peak_hour": "00"' "$OUT/one/summary.json" && ok "单条 00 点 JSON peak_hour 保持 00（不是 0）" || bad "单条 00 点 JSON peak_hour 不对"

echo
echo "结果: $PASS 通过, $FAIL 失败"
[[ $FAIL -eq 0 ]]
