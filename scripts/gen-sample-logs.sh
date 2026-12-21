#!/usr/bin/env bash
# =============================================================================
# scripts/gen-sample-logs.sh —— 生成「格式与 nginx 一致」的样例访问日志
#
# 为什么需要它：
#   本项目的 data/logs 是**输入目录**（容器以 :ro 挂载，只用于展示/校验），
#   nginx 的访问日志走 stdout（12-Factor + 让 json-file 驱动做 size 轮转），
#   所以容器**不会**在 data/logs 里写 access.log。
#   analyze.sh 的入参 LOG_PATH 默认就是 data/logs/access.log ——
#   没人投放这个文件时，deploy.sh 会在日志预检时退出。
#   这个脚本把「准备 10 万行样例日志」变成一个可重复执行的命令，消除该失败模式。
#
# 用法：
#   ./scripts/gen-sample-logs.sh                    # 生成 10 万行到 data/logs/access.log
#   ./scripts/gen-sample-logs.sh --lines 2000       # 小样本（调试用）
#   ./scripts/gen-sample-logs.sh --days 14          # 时间跨度 14 天（按小时趋势更明显）
#   ./scripts/gen-sample-logs.sh --force            # 已存在也覆盖
#   ./scripts/gen-sample-logs.sh --out /tmp/a.log   # 指定输出
#
# 幂等：目标文件已存在且非空时直接跳过并 exit 0（不加 --force 不会覆盖）
# 退出码：0 成功/已存在跳过；1 运行失败；2 参数错误；3 缺少依赖
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$SCRIPT_DIR"

PROG=${0##*/}
OUT="data/logs/access.log"
LOG_LINE_COUNT=100000
DAYS=7
SEED=20261130
FORCE=0

usage() {
    cat <<'EOF'
用法: scripts/gen-sample-logs.sh [选项]

  -n, --lines <N>   生成行数（默认 100000）
  -d, --days <N>    时间跨度天数（默认 7，日志时间分布在这 N 天内）
  -o, --out <文件>  输出路径（默认 data/logs/access.log）
  -s, --seed <N>    随机种子（默认 20261130，日期与 awk 实现会影响结果）
  -f, --force       目标已存在时覆盖
  -h, --help        显示本帮助

说明：
  输出格式与 conf/nginx.conf 的 log_format main 一致（combined + rt=）：
    10.0.3.42 - - [29/Nov/2026:21:07:33 +0800] "GET /a HTTP/1.1" 200 18342 "-" "UA" rt=0.021
  前 9 列就是 analyze.sh 解析的 $1 IP、$4 时间、$7 URL、$9 状态码。
EOF
}

while (( $# )); do
    case "$1" in
        -n|--lines) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; LOG_LINE_COUNT=$2; shift 2 ;;
        -d|--days)  [[ $# -ge 2 ]] || { usage >&2; exit 2; }; DAYS=$2;  shift 2 ;;
        -o|--out)   [[ $# -ge 2 ]] || { usage >&2; exit 2; }; OUT=$2;   shift 2 ;;
        -s|--seed)  [[ $# -ge 2 ]] || { usage >&2; exit 2; }; SEED=$2;  shift 2 ;;
        -f|--force) FORCE=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *) printf '%s: 未知选项 %s\n' "$PROG" "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ $LOG_LINE_COUNT =~ ^[0-9]+$ ]] && (( LOG_LINE_COUNT > 0 )) || { printf '%s: --lines 必须是正整数\n' "$PROG" >&2; exit 2; }
[[ $DAYS  =~ ^[0-9]+$ ]] && (( DAYS  > 0 )) || { printf '%s: --days 必须是正整数\n' "$PROG" >&2; exit 2; }
[[ $SEED  =~ ^[0-9]+$ ]] || { printf '%s: --seed 必须是整数\n' "$PROG" >&2; exit 2; }

command -v awk >/dev/null 2>&1 || { printf '%s: 缺少依赖 awk\n' "$PROG" >&2; exit 3; }
command -v date >/dev/null 2>&1 || { printf '%s: 缺少依赖 date\n' "$PROG" >&2; exit 3; }

mkdir -p -- "$(dirname -- "$OUT")"

if [[ -s $OUT && $FORCE -eq 0 ]]; then
    printf '%s 已存在（%s 行），跳过。要重新生成请加 --force\n' \
        "$OUT" "$(wc -l < "$OUT" 2>/dev/null || echo '?')"
    exit 0
fi

TMP="$OUT.tmp.$$"
trap 'rm -f -- "$TMP"' EXIT

# 以「今天 00:00」为基准，往前铺 DAYS 天
TODAY_EPOCH=$(date -d "$(date +%F) 00:00:00" +%s 2>/dev/null || date +%s)

# 日期表交给 awk：避免依赖 gawk 的 strftime()（Ubuntu 默认 awk 是 mawk，
# 不保证有 strftime），这里用 GNU date 预生成 DAYS 个 "DD/Mon/YYYY" 字符串。
DATE_TABLE=""
for ((i = 0; i < DAYS; i++)); do
    d=$(LC_ALL=C date -d "-${i} day" '+%d/%b/%Y')
    DATE_TABLE="${DATE_TABLE:+$DATE_TABLE,}$d"
done

LC_ALL=C awk -v n="$LOG_LINE_COUNT" -v days="$DAYS" -v seed="$SEED" -v base="$TODAY_EPOCH" -v dates="$DATE_TABLE" '
BEGIN {
    srand(seed)

    # ---- URL 池（带权重：前几个是热点页面，模拟真实访问分布）----
    np = 14
    P[1]  = "/course/linux/index.html";      PW[1]  = 180
    P[2]  = "/course/linux/ch11.html";       PW[2]  = 120
    P[3]  = "/course/linux/ch13.html";       PW[3]  = 110
    P[4]  = "/course/linux/ch12.html";       PW[4]  = 95
    P[5]  = "/static/app.js";                PW[5]  = 85
    P[6]  = "/static/style.css";             PW[6]  = 80
    P[7]  = "/course/linux/lab3.html";       PW[7]  = 70
    P[8]  = "/course/linux/lab2.html";       PW[8]  = 60
    P[9]  = "/login";                        PW[9]  = 55
    P[10] = "/api/summary";                  PW[10] = 45
    P[11] = "/course/linux/faq.html";        PW[11] = 35
    P[12] = "/favicon.ico";                  PW[12] = 30
    P[13] = "/upload/submit";                PW[13] = 20
    P[14] = "/course/linux/ch14.html";       PW[14] = 18
    ptot = 0
    for (i = 1; i <= np; i++) { ptot += PW[i]; CUM[i] = ptot }

    # ---- 按小时权重（模拟白天高峰、凌晨低谷）----
    split("12 8 6 5 6 12 28 55 92 118 130 126 96 112 138 128 104 86 62 52 44 34 24 16", HW, " ")
    htot = 0
    for (h = 0; h < 24; h++) { htot += HW[h+1]; HC[h] = htot }
    maxday = days - 1
    ndates = split(dates, DT, ",")

    # ---- 状态码权重 ----
    ns = 8
    S[1]=200; SW[1]=870;  S[2]=200; SW[2]=90;   S[3]=304; SW[3]=70
    S[4]=301; SW[4]=20;   S[5]=404; SW[5]=28;   S[6]=500; SW[6]=8
    S[7]=502; SW[7]=4;    S[8]=503; SW[8]=3
    stot = 0
    for (i = 1; i <= ns; i++) { stot += SW[i]; SCUM[i] = stot }

    # ---- User-Agent 池 ----
    nua = 5
    UA[1] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124.0"
    UA[2] = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_4) AppleWebKit/605.1.15 Safari/17.4"
    UA[3] = "Mozilla/5.0 (X11; Linux x86_64; rv:125.0) Gecko/20100101 Firefox/125.0"
    UA[4] = "curl/8.5.0"
    UA[5] = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) Mobile/15E148 Safari/604.1"

    for (k = 0; k < n; k++) {
        r = rand() * ptot
        pi = 1
        while (pi < np && CUM[pi] < r) pi++

        r = rand() * htot
        hh = 0
        while (hh < 23 && HC[hh] < r) hh++

        r = rand() * stot
        si = 1
        while (si < ns && SCUM[si] < r) si++

        day = int(rand() * (maxday + 1))
        mi  = int(rand() * 60)
        ss  = int(rand() * 60)
        ts  = base - day * 86400 + hh * 3600 + mi * 60 + ss

        # IP 池：最多 16000 个不同地址（让「独立 IP」指标有意义）
        ip = sprintf("10.%d.%d.%d", int(rand()*4), int(rand()*16), int(rand()*250) + 1)

        bytes = int(rand() * 48000) + 200
        if (S[si] >= 500) bytes = int(rand() * 900) + 100
        rt = sprintf("%.3f", rand() * 0.4 + 0.002)

        method = (P[pi] == "/upload/submit") ? "POST" : "GET"

        printf "%s - - [%s] \"%s %s HTTP/1.1\" %d %d \"-\" \"%s\" rt=%s\n",
            ip, DT[day + 1] ":" sprintf("%02d:%02d:%02d", hh, mi, ss) " +0800",
            method, P[pi], S[si], bytes, UA[int(rand()*nua)+1], rt
    }
}' > "$TMP"

if [[ ! -s $TMP ]]; then
    printf '%s: 生成失败（输出为空）\n' "$PROG" >&2
    exit 1
fi

mv -- "$TMP" "$OUT"
trap - EXIT

printf '已生成 %s：%s 行、%s KB、时间跨度 %s 天\n' \
    "$OUT" "$(wc -l < "$OUT")" "$(( $(wc -c < "$OUT") / 1024 ))" "$DAYS"
printf '抽样（第 1 行与最后 1 行）：\n'
head -n 1 "$OUT" | sed 's/^/  /'
tail -n 1 "$OUT" | sed 's/^/  /'
printf '字段自检（$1=IP $4=时间 $7=URL $9=状态码）：\n'
LC_ALL=C awk 'NR==1{printf "  $1=%s  $4=%s  $7=%s  $9=%s\n", $1, $4, $7, $9}' "$OUT"
