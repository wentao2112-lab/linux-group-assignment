#!/usr/bin/env bash
# M2 验收自测：指标断言、确定性、看板与 CSV 一致、参数与退出码
# 用法: bash tests/script-b/verify.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT" || exit 1

SAMPLE=tests/script-b/data/sample-access.log
PASS=0
FAIL=0
ok()  { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
bad() { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL+1)); }

OUT=$(mktemp -d)
trap 'rm -rf "$OUT" "$OUT2" 2>/dev/null' EXIT
OUT2=$(mktemp -d)

# 从 summary.csv 取某一项：类别 项目 [文件]
csvval() {
  local cat="$1" item="$2" f="${3:-$OUT/summary.csv}"
  awk -v c="\"$cat\"" -v i="\"$item\"" -F',' '
    $1 == c && $2 == i { v = $3; gsub(/"/, "", v); sub(/\r$/, "", v); print v; exit }' "$f"
}

bash analyze.sh --log "$SAMPLE" --top 3 --out "$OUT" >/dev/null 2>&1   || { echo "分析执行失败，终止"; exit 1; }

echo "== 1. 六类指标断言（期望值由人工逐个核算） =="
expect() { # 说明 期望 实际
  if [[ "$2" == "$3" ]]; then ok "$1 = $3"; else bad "$1 期望 $2 实际 $3"; fi
}
expect "总请求数"       20 "$(csvval 总览 总请求数)"
expect "独立IP数"        5 "$(csvval 总览 独立IP数)"
expect "5xx总数"         3 "$(csvval 总览 5xx总数)"
expect "访问高峰时段"    "09时(8次)" "$(csvval 总览 访问高峰时段)"
expect "TOP1 /index.html" 10 "$(csvval TOP_URL '1:/index.html')"
expect "TOP2 /api/status"  8 "$(csvval TOP_URL '2:/api/status')"
expect "TOP3 /missing"     2 "$(csvval TOP_URL '3:/missing')"
expect "状态码 200"     14 "$(csvval 状态码 200)"
expect "状态码 301"      1 "$(csvval 状态码 301)"
expect "状态码 404"      2 "$(csvval 状态码 404)"
expect "状态码 500"      2 "$(csvval 状态码 500)"
expect "状态码 503"      1 "$(csvval 状态码 503)"
expect "小时 09"         8 "$(csvval 小时 09)"
expect "小时 13"         7 "$(csvval 小时 13)"
expect "小时 22"         5 "$(csvval 小时 22)"
expect "小时 03(无请求)" 0 "$(csvval 小时 03)"

echo
echo "== 2. 重复运行结果一致（不追加、不含时间戳） =="
bash analyze.sh --log "$SAMPLE" --top 3 --out "$OUT2" >/dev/null 2>&1
if diff -q "$OUT/report.md" "$OUT2/report.md" >/dev/null 2>&1; then
  ok "report.md 两次运行完全一致"
else
  bad "report.md 两次运行不一致"
fi
if diff -q "$OUT/summary.csv" "$OUT2/summary.csv" >/dev/null 2>&1; then
  ok "summary.csv 两次运行完全一致"
else
  bad "summary.csv 两次运行不一致"
fi
before=$(awk 'END{print NR}' "$OUT2/summary.csv")
bash analyze.sh --log "$SAMPLE" --top 3 --out "$OUT2" >/dev/null 2>&1
after=$(awk 'END{print NR}' "$OUT2/summary.csv")
expect "重复写同一目录行数不变" "$before" "$after"

echo
echo "== 3. 看板与 summary.csv 数值一致 =="
cards=$(grep -o '<div class="v">[^<]*</div>' "$OUT/dashboard.html" | sed 's/<[^>]*>//g' | paste -sd'|' -)
want="$(csvval 总览 总请求数)|$(csvval 总览 独立IP数)|$(csvval 总览 5xx总数)|$(csvval 总览 访问高峰时段)"
expect "看板卡片数值" "$want" "$cards"
if grep -q '<td>1</td><td>/index.html</td><td>10</td>' "$OUT/dashboard.html"; then
  ok "看板 TOP1 表格与 CSV 一致"
else
  bad "看板 TOP1 表格与 CSV 不一致"
fi

echo
echo "== 4. 参数、退出码与异常输入 =="
run() { bash analyze.sh "$@" >/dev/null 2>&1; echo $?; }
expect "--help 退出码"            0 "$(run --help)"
expect "缺 --log 退出码"          2 "$(run)"
expect "未知参数 退出码"          2 "$(run --bogus)"
expect "--top 非法 退出码"        2 "$(run --log $SAMPLE --top 0)"
expect "日志不存在 退出码"        1 "$(run --log /nonexistent.log --top 3 --out $OUT2)"
expect "输出目录不可写 退出码"    1 "$(run --log $SAMPLE --top 3 --out /proc/nope)"

echo
echo "== 5. 无 5xx 的日志仍能出报表 =="
grep -v ' 5[0-9][0-9] ' "$SAMPLE" > "$OUT/clean.log"
expect "无 5xx 日志 退出码"       0 "$(run --log "$OUT/clean.log" --top 3 --out "$OUT2")"
expect "无 5xx 日志 5xx 计数"     0 "$(csvval 总览 5xx总数 "$OUT2/summary.csv")"
if grep -q '没有 5xx' "$OUT2/report.md"; then
  ok "无 5xx 时报告给出明确说明"
else
  bad "无 5xx 时报告缺少说明"
fi

echo
echo "结果: $PASS 通过, $FAIL 失败"
[[ $FAIL -eq 0 ]]
