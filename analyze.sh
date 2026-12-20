#!/usr/bin/env bash
#
# analyze.sh - 日志分析：从 nginx 访问日志生成 Markdown、CSV、JSON 与离线快照
# 模块：M2（脚本开发 B）
# 依赖：bash awk sort sed cut tr（.gz 日志额外需要 gzip）
#
# 用法：./analyze.sh --log data/logs/access.log [--top 10] [--out out]
# 退出码：0 成功；1 运行期错误（文件不存在/解压失败）；2 用法错误（缺参/未知参数）
#
set -euo pipefail

PROG=${0##*/}
LOG=""
TOP=10
OUT="out"

log()  { printf '[%s] %s\n' "$(date +%T)" "$*"; }
die()  { log "错误: $*"; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || { log "缺少依赖: $1"; exit 1; }; }
json_str() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

usage() {
  cat <<EOF
用法: $PROG --log <日志文件> [--top N] [--out 输出目录]

  --log <file>   必填。nginx 访问日志（combined 格式），支持 .gz 压缩日志
  --top <N>      TOP N URL 的数量，默认 10
  --out <dir>    报告输出目录，默认 out
  -h, --help     显示本帮助并退出

示例:
  ./$PROG --log data/logs/access.log --top 10 --out out
  ./$PROG --log data/logs/access.log.gz --top 20

输出:
  <out>/report.md    完整分析报告（6 类指标）
  <out>/summary.csv  机器可读汇总（可直接用 Excel 打开）
  <out>/summary.json  在线看板数据
  <out>/report-snapshot.html  离线看板
EOF
}

# ---------- 参数解析 ----------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --log)      [[ $# -ge 2 ]] || { log "--log 需要一个文件路径"; usage; exit 2; }
                LOG=$2; shift 2 ;;
    --log=*)    LOG=${1#*=}; shift ;;
    --top)      [[ $# -ge 2 ]] || { log "--top 需要一个数字"; usage; exit 2; }
                TOP=$2; shift 2 ;;
    --top=*)    TOP=${1#*=}; shift ;;
    --out)      [[ $# -ge 2 ]] || { log "--out 需要一个目录路径"; usage; exit 2; }
                OUT=$2; shift 2 ;;
    --out=*)    OUT=${1#*=}; shift ;;
    -h|--help)  usage; exit 0 ;;
    *)          log "未知参数: $1"; usage; exit 2 ;;
  esac
done

# ---------- 参数校验 ----------
if [[ -z $LOG ]]; then
  log "缺少必填参数 --log"
  usage
  exit 2
fi

if [[ ! $TOP =~ ^[1-9][0-9]*$ ]]; then
  log "--top 必须是大于 0 的整数，收到: $TOP"
  exit 2
fi

if [[ -z $OUT ]]; then
  usage >&2
  exit 2
fi

need awk
need sort
need sed
need cut
need tr

if [[ ! -f $LOG ]]; then
  log "错误: 日志文件不存在: $LOG" >&2
  log "请准备访问日志。默认路径可在项目根目录执行 make sample-logs 生成演示数据。" >&2
  exit 1
fi
[[ -r $LOG ]] || die "日志文件不可读: $LOG"

if [[ $LOG == *.gz ]]; then
  need gzip
fi

# ---------- 准备 ----------
mkdir -p "$OUT"
OUT=${OUT%/}

TMP=$(mktemp) || die "无法创建临时文件"
trap 'rm -f "$TMP"' EXIT

# 统一输入：.gz 先解压；顺带去掉 CRLF 的 \r，避免 $9 变成 "200\r" 导致正则失配
if [[ $LOG == *.gz ]]; then
  log "检测到 .gz 日志，先解压到临时文件"
  gzip -cd -- "$LOG" | tr -d '\r' | awk 'NF' > "$TMP" || die "解压失败: $LOG"
else
  tr -d '\r' < "$LOG" | awk 'NF' > "$TMP" || die "读取失败: $LOG"
fi

LINES=$(awk 'END{print NR+0}' "$TMP")
if [[ $LINES -eq 0 ]]; then
  log "警告: 日志内容为空，所有指标将输出 0"
else
  # 格式自检：nginx combined 的第 9 列必须是 3 位数字状态码。
  # 若过半的行对不上，多半是队友换了 log_format，此时指标会悄悄全错，必须喊出来。
  read -r PARSED BAD <<< "$(awk '
    NF { c++; if ($9 !~ /^[0-9][0-9][0-9]$/) b++ }
    END { printf "%d %d\n", c+0, b+0 }' "$TMP")"
  if [[ $PARSED -gt 0 && $((BAD * 2)) -gt $PARSED ]]; then
    log "警告: $BAD/$PARSED 行不符合 nginx combined 格式（第 9 列不是状态码）"
    log "      请确认 web 容器的 log_format 与 conf/ 中的配置一致，否则指标不可信"
  fi
fi

# ---------- 指标计算 ----------
# nginx combined: $1 客户端IP  $4 [时间  $7 URL  $9 状态码
TOTAL=$(awk 'END{print NR+0}' "$TMP")
IPS=$(awk '!seen[$1]++{c++} END{print c+0}' "$TMP")
FIVEXX=$(awk '$9 ~ /^5/{c++} END{print c+0}' "$TMP")

# 读完整个排序结果，避免 head 提前退出导致 pipefail 将大日志误判为失败。
TOP_LIST=$(awk '{u[$7]++} END{for (k in u) printf "%d\t%s\n", u[k], k}' "$TMP" \
             | sort -rn -k1,1 -k2,2 \
             | awk -v limit="$TOP" 'NR<=limit')

STATUS_LIST=$(awk '{c[$9]++} END{for (k in c) printf "%d\t%s\n", c[k], k}' "$TMP" \
             | sort -rn -k1,1)

FIVEXX_LIST=$(awk '$9 ~ /^5/{c[$9"\t"$7]++} END{for (k in c) printf "%d\t%s\n", c[k], k}' "$TMP" \
             | sort -rn -k1,1 \
             | awk 'NR<=20')

HOUR_LIST=$(awk '
  {
    n = split($4, t, ":")
    if (n < 2) next
    h = substr(t[2], 1, 2)
    if (h ~ /^[0-9][0-9]$/) c[h]++
  }
  END { for (i = 0; i < 24; i++) { k = sprintf("%02d", i); printf "%s\t%d\n", k, c[k]+0 } }
' "$TMP")

PEAK_LINE=$(printf '%s\n' "$HOUR_LIST" | sort -rn -k2,2 | awk 'NR==1')
PEAK_COUNT=$(printf '%s' "$PEAK_LINE" | cut -f2)
# 空日志时 24 小时全为 0，排序仍会选出 23 时——不能谎报一个高峰小时。
# 高峰小时数为 0 时：报表与快照显示「—」，CSV/JSON 的 peak_hour 留空。
if [[ ${PEAK_COUNT:-0} -gt 0 ]]; then
  PEAK_HOUR_NUM=$(printf '%s' "$PEAK_LINE" | cut -f1)
  PEAK_HOUR=$(printf '%s' "$PEAK_LINE" | awk -F'\t' '{printf "%s时(%d次)", $1, $2}')
else
  PEAK_HOUR_NUM=""
  PEAK_HOUR="—"
fi

# ---------- report.md ----------
{
  printf '# 访问日志分析报告\n\n'
  printf -- '- 日志文件：`%s`\n' "$LOG"
  printf -- '- 总行数：%d\n' "$LINES"
  printf -- '- 离线快照：`report-snapshot.html`（同目录，双击可看，无需服务器）\n'
  printf -- '- TOP N：%d\n\n' "$TOP"

  printf '## 1. 总览\n\n'
  printf '| 指标 | 数值 |\n| --- | --- |\n'
  printf '| 总请求数 | %d |\n' "$TOTAL"
  printf '| 独立 IP 数 | %d |\n' "$IPS"
  printf '| 5xx 响应数 | %d |\n' "$FIVEXX"
  if [[ $TOTAL -gt 0 ]]; then
    printf '| 5xx 占比 | %.2f%% |\n' "$(awk -v a="$FIVEXX" -v b="$TOTAL" 'BEGIN{printf "%.2f", (b>0 ? a*100/b : 0)}')"
  fi
  printf '| 访问高峰时段 | %s |\n\n' "$PEAK_HOUR"

  printf '## 2. TOP %d URL\n\n' "$TOP"
  if [[ -z $TOP_LIST ]]; then
    printf '_无数据_\n\n'
  else
    printf '| 排名 | URL | 请求数 |\n| --- | --- | --- |\n'
    printf '%s\n' "$TOP_LIST" | awk -F'\t' '{printf "| %d | %s | %d |\n", NR, $2, $1}'
    printf '\n'
  fi

  printf '## 3. 状态码分布\n\n'
  if [[ -z $STATUS_LIST ]]; then
    printf '_无数据_\n\n'
  else
    printf '| 状态码 | 请求数 | 占比 |\n| --- | --- | --- |\n'
    printf '%s\n' "$STATUS_LIST" | awk -F'\t' -v t="$TOTAL" '{p = (t>0 ? $1*100/t : 0); printf "| %s | %d | %.2f%% |\n", $2, $1, p}'
    printf '\n'
  fi

  printf '## 4. 5xx 明细\n\n'
  if [[ $FIVEXX -eq 0 ]]; then
    printf '_本次日志中没有 5xx 响应_\n\n'
  elif [[ -z $FIVEXX_LIST ]]; then
    printf '_无法解析 5xx 明细_\n\n'
  else
    printf '| 状态码 | URL | 次数 |\n| --- | --- | --- |\n'
    printf '%s\n' "$FIVEXX_LIST" | awk -F'\t' '{printf "| %s | %s | %d |\n", $2, $3, $1}'
    printf '\n'
  fi

  printf '## 5. 按小时请求趋势\n\n'
  printf '| 小时 | 请求数 | 趋势 |\n| --- | --- | --- |\n'
  printf '%s\n' "$HOUR_LIST" | awk -F'\t' '
    { v[NR] = $2; if ($2 > m) m = $2 }
    END {
      for (i = 1; i <= NR; i++) {
        bar = ""
        if (m > 0) { n = int(v[i] * 40 / m); for (j = 0; j < n; j++) bar = bar "#" }
        printf "| %02d | %d | %s |\n", i-1, v[i], bar
      }
    }'
  printf '\n'
} > "$OUT/report.md"

# ---------- summary.csv（两列 metric,value） ----------
# 与 dashboard/app.js 的退化契约对齐：表头必须是 metric,value；
# key 用 total / unique_ips / 5xx / peak_hour 这四种命名，看板能直接取到 KPI。
# 带 UTF-8 BOM，Excel 双击打开中文不乱码。
{
  printf '\xEF\xBB\xBF'
  printf 'metric,value\n'
  printf 'total,%d\n' "$TOTAL"
  printf 'unique_ips,%d\n' "$IPS"
  printf '5xx,%d\n' "$FIVEXX"
  printf 'peak_hour,%s\n' "$PEAK_HOUR_NUM"

  if [[ -n $TOP_LIST ]]; then
    printf '%s\n' "$TOP_LIST" | awk -F'\t' '{ u = $2; gsub(/,/, "%2C", u); printf "top_%d_url,%s\n", NR, u }'
    printf '%s\n' "$TOP_LIST" | awk -F'\t' '{ printf "top_%d_count,%d\n", NR, $1 }'
  fi

  if [[ -n $STATUS_LIST ]]; then
    printf '%s\n' "$STATUS_LIST" | awk -F'\t' '{ printf "status_%s,%d\n", $2, $1 }'
  fi

  printf '%s\n' "$HOUR_LIST" | awk -F'\t' '{ printf "hour_%s,%d\n", $1, $2 }'
} > "$OUT/summary.csv"

# ---------- summary.json（主契约：dashboard/app.js 优先读它） ----------
# 字段与 dashboard/app.js 完全对齐：total/unique_ips/five_xx/peak_hour/
# top_pages[{url,count}]/status{code:count}/hourly[{hour,count}]。
# 特意不写 generated_at：同一输入重复运行必须字节级一致，墙钟时间会破坏这一点。
{
  printf '{\n'
  printf '  "log_file": "%s",\n' "$(json_str "$LOG")"
  printf '  "total": %d,\n' "$TOTAL"
  printf '  "unique_ips": %d,\n' "$IPS"
  printf '  "five_xx": %d,\n' "$FIVEXX"
  printf '  "peak_hour": "%s",\n' "$PEAK_HOUR_NUM"

  printf '  "top_pages": ['
  first=1
  while IFS=$'\t' read -r cnt url; do
    [[ -z ${cnt:-} ]] && continue
    (( first )) || printf ', '
    printf '{"url": "%s", "count": %d}' "$(json_str "$url")" "$cnt"
    first=0
  done <<< "${TOP_LIST:-}"
  printf '],\n'

  printf '  "status": {'
  if [[ -n $STATUS_LIST ]]; then
    printf '%s\n' "$STATUS_LIST" | awk -F'\t' '{ printf "%s\"%s\": %d", (NR>1?", ":""), $2, $1 }'
  fi
  printf '},\n'

  printf '  "hourly": ['
  printf '%s\n' "$HOUR_LIST" | awk -F'\t' '{ printf "%s{\"hour\": \"%s\", \"count\": %d}", (NR>1?", ":""), $1, $2 }'
  printf ']\n'
  printf '}\n'
} > "$OUT/summary.json"

# ---------- report-snapshot.html（离线快照：数值内嵌，双击即可查看，不需服务器） ----------
# 与 dashboard/ 的分工：仓库里的 dashboard/ 是正式看板，经 nginx 提供、靠 fetch 读 summary.json；
# 本文件是 analyze.sh 附带生成的离线快照，用于断网、无容器或 deploy 未发布 json 时快速核对指标。
HTML_TOP=$(printf '%s\n' "${TOP_LIST:-}" | awk -F'\t' '
  function esc(s) { gsub(/&/, "&amp;", s); gsub(/</, "\\&lt;", s); gsub(/>/, "\\&gt;", s); return s }
  NF { printf "<tr><td>%d</td><td>%s</td><td>%d</td></tr>\n", NR, esc($2), $1 }')

HTML_STATUS=$(printf '%s\n' "${STATUS_LIST:-}" | awk -F'\t' -v t="$TOTAL" '
  NF { printf "<tr><td>%s</td><td>%d</td><td>%.2f%%</td></tr>\n", $2, $1, (t > 0 ? $1 * 100 / t : 0) }')

HTML_FIVEXX=$(printf '%s\n' "${FIVEXX_LIST:-}" | awk -F'\t' '
  function esc(s) { gsub(/&/, "&amp;", s); gsub(/</, "\\&lt;", s); gsub(/>/, "\\&gt;", s); return s }
  NF { printf "<tr><td>%s</td><td>%s</td><td>%d</td></tr>\n", $2, esc($3), $1 }')

HTML_HOUR=$(printf '%s\n' "${HOUR_LIST:-}" | awk -F'\t' '
  { v[NR] = $2; if ($2 > m) m = $2 }
  END {
    for (i = 1; i <= NR; i++) {
      bar = ""
      if (m > 0) { n = int(v[i] * 40 / m); for (j = 0; j < n; j++) bar = bar "█" }
      printf "<tr><td>%02d</td><td>%d</td><td>%s</td></tr>\n", i - 1, v[i], bar
    }
  }')

HTML_TOP=${HTML_TOP:-'<tr><td colspan="3">无数据</td></tr>'}
HTML_STATUS=${HTML_STATUS:-'<tr><td colspan="3">无数据</td></tr>'}
HTML_FIVEXX=${HTML_FIVEXX:-'<tr><td colspan="3">无数据</td></tr>'}

{
  cat <<EOF
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>访问日志报告快照 · logops</title>
<style>
 body{margin:0;background:#f5f6f8;color:#1f2328;font-family:-apple-system,"Segoe UI","Microsoft YaHei",sans-serif}
 header{background:#24292f;color:#fff;padding:16px 24px}
 header h1{margin:0;font-size:18px;font-weight:600}
 main{max-width:1080px;margin:0 auto;padding:24px}
 .cards{display:flex;flex-wrap:wrap;gap:12px;margin-bottom:20px}
 .card{background:#fff;border:1px solid #d0d7de;border-radius:8px;padding:14px 18px;min-width:140px;flex:1}
 .card .k{font-size:12px;color:#57606a}
 .card .v{font-size:24px;font-weight:600;margin-top:4px}
 section{background:#fff;border:1px solid #d0d7de;border-radius:8px;padding:16px 18px;margin-bottom:16px}
 section h2{margin:0 0 12px;font-size:15px}
 table{border-collapse:collapse;width:100%;font-size:13px}
 th,td{border-bottom:1px solid #eaeef2;padding:6px 8px;text-align:left}
 th{color:#57606a;font-weight:600}
 footer{text-align:center;color:#57606a;font-size:12px;padding:0 24px 28px}
</style>
</head>
<body>
<header><h1>访问日志报告快照 · logops</h1></header>
<main>
  <div class="cards">
    <div class="card"><div class="k">总请求数</div><div class="v">$TOTAL</div></div>
    <div class="card"><div class="k">独立 IP 数</div><div class="v">$IPS</div></div>
    <div class="card"><div class="k">5xx 响应数</div><div class="v">$FIVEXX</div></div>
    <div class="card"><div class="k">访问高峰时段</div><div class="v">$PEAK_HOUR</div></div>
  </div>
  <section><h2>TOP $TOP URL</h2>
    <table><thead><tr><th>#</th><th>URL</th><th>请求数</th></tr></thead><tbody>
$HTML_TOP
    </tbody></table>
  </section>
  <section><h2>状态码分布</h2>
    <table><thead><tr><th>状态码</th><th>请求数</th><th>占比</th></tr></thead><tbody>
$HTML_STATUS
    </tbody></table>
  </section>
  <section><h2>5xx 明细</h2>
    <table><thead><tr><th>状态码</th><th>URL</th><th>次数</th></tr></thead><tbody>
$HTML_FIVEXX
    </tbody></table>
  </section>
  <section><h2>按小时请求趋势</h2>
    <table><thead><tr><th>小时</th><th>请求数</th><th>趋势</th></tr></thead><tbody>
$HTML_HOUR
    </tbody></table>
  </section>
</main>
<footer>离线快照：数值由 analyze.sh 在生成 report.md / summary.csv / summary.json 的同一趟计算中内嵌，四者同源。<br>正式看板由容器的 <code>/dashboard/</code> 提供（读取 summary.json），本页在无容器或断网时使用。</footer>
</body>
</html>
EOF
} > "$OUT/report-snapshot.html"

log "分析完成：总请求 $TOTAL，独立 IP $IPS，5xx $FIVEXX"
log "报告已生成：$OUT/report.md"
log "汇总已生成：$OUT/summary.csv"
log "看板数据已生成：$OUT/summary.json"
log "离线快照已生成：$OUT/report-snapshot.html"
