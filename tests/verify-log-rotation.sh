#!/usr/bin/env bash
# =============================================================================
# tests/verify-log-rotation.sh —— 日志轮转（选做②）的「7 天保留」实证
#
# 与刘柏宏的联调点：本脚本用 conf/logrotate.d/logops 模板做一次真实轮转，
# 证明 daily + rotate 7 + dateext + compress 这一组参数确实只保留 7 份。
#
# 安全设计：**全程在临时目录里演练**（$WORK/root 假装成仓库根目录），
# 一点不碰仓库里的 data/logs —— 否则会截断现场要用的样本日志。
#
# 用法：
#   ./tests/verify-log-rotation.sh            # 演练、断言、自动清理
#   ./tests/verify-log-rotation.sh --keep     # 保留现场（会打印目录），便于截图
# 退出码：0 通过；1 失败；2 参数错误；3 缺依赖
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$SCRIPT_DIR"

KEEP=0
while (( $# )); do
    case "$1" in
        --keep) KEEP=1; shift ;;
        -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) printf '未知选项：%s\n' "$1" >&2; exit 2 ;;
    esac
done

command -v logrotate >/dev/null 2>&1 || { printf '缺少 logrotate（sudo apt install logrotate）\n' >&2; exit 3; }
[[ -f conf/logrotate.d/logops ]] || { printf '缺少模板 conf/logrotate.d/logops\n' >&2; exit 3; }

WORK=$(mktemp -d -t logops-rotate.XXXXXX)
ROOT="$WORK/root"                 # 演练用的「假仓库根目录」
CONF="$WORK/logops.rotate"
TMP_STATE="$WORK/state"
LOGDIR="$ROOT/data/logs"

cleanup() {
    if (( KEEP )); then
        printf '\n==> 现场已保留（--keep），可截图：%s\n' "$WORK"
    else
        rm -rf -- "$WORK"
    fi
}
trap cleanup EXIT

mkdir -p "$LOGDIR" "$ROOT/out"
PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n' "$*"; }

printf '==> 生成轮转配置（把模板里的 __LOGOPS_ROOT__ 换成演练目录）\n'
sed "s#__LOGOPS_ROOT__#$ROOT#g" conf/logrotate.d/logops > "$CONF"
printf '    演练目录：%s\n' "$ROOT"

printf '==> 造数据：1 个活动日志 + 10 个历史归档（相对今天往前 1..10 天）\n'
REPO_LOG="$SCRIPT_DIR/data/logs/access.log"
BEFORE_SHA=""
if [[ -f $REPO_LOG ]]; then
    BEFORE_SHA=$(sha256sum "$REPO_LOG" | awk '{print $1}')
    printf '    仓库样例日志：%s（sha256 %s…）\n' "$REPO_LOG" "$BEFORE_SHA"
fi
ACTIVE="$LOGDIR/access.log"
printf '10.0.0.1 - - [26/Nov/2026:10:00:00 +0800] "GET / HTTP/1.1" 200 512 "-" "curl/8"\n' > "$ACTIVE"
for i in $(seq 1 10); do
    d=$(date -d "-${i} day" +%Y%m%d)
    printf 'archive day %s\n' "$i" | gzip -9 > "$LOGDIR/access.log-${d}.gz"
done
before=$(find "$LOGDIR" -maxdepth 1 -name 'access.log-*' | wc -l | tr -d ' ')
printf '    历史归档数：%s\n' "$before"

printf '==> 强制轮转一次（logrotate -f，临时 state，不动系统配置）\n'
if logrotate -f -s "$TMP_STATE" "$CONF" 2>"$WORK/err.log"; then
    ok "logrotate 执行成功"
else
    printf '    logrotate 输出：\n'; sed 's/^/      /' "$WORK/err.log" >&2 || true
    bad "logrotate 执行失败"
fi
sed 's/^/      /' "$WORK/err.log" 2>/dev/null || true

after=$(find "$LOGDIR" -maxdepth 1 -name 'access.log-*' | wc -l | tr -d ' ')
printf '    轮转后历史归档数：%s\n' "$after"
# 列一下保留的文件（-printf 是 GNU find 专有，busybox 没有 → 用 ls + awk，两个环境都能跑）
ls -l "$LOGDIR"/access.log-* 2>/dev/null | awk '{printf "      %s  %s 字节\n", $9, $5}' | sort || true

# 断言 1：保留份数 = rotate 7
if (( after == 7 )); then
    ok "保留 7 份（daily + rotate 7 生效）"
else
    bad "保留份数 ${after}，期望 7（检查 conf/logrotate.d/logops 的 rotate 值）"
fi

# 断言 2：活动日志已被轮转（出现今天的归档；delaycompress 下不带 .gz）
today=$(date +%Y%m%d)
if compgen -G "$LOGDIR/access.log-${today}*" >/dev/null; then
    ok "活动日志已被轮转出今天的归档（access.log-${today}*）"
else
    bad "没有找到今天的归档（dateext 未生效？）"
fi

# 断言 3：压缩生效 —— delaycompress 允许最新一份暂不压缩，其余历史归档必须全部 .gz
shopt -s nullglob
arch_files=( "$LOGDIR"/access.log-* )
shopt -u nullglob
newest="${arch_files[${#arch_files[@]}-1]:-}"
uncompressed_old=0
for f in "${arch_files[@]}"; do
    [[ $f == "$newest" ]] && continue
    if [[ $f != *.gz ]]; then
        uncompressed_old=$((uncompressed_old+1))
        printf '      非最新却未压缩：%s\n' "$(basename "$f")"
    fi
done
if (( ${#arch_files[@]} > 0 && uncompressed_old == 0 )); then
    ok "除最新一份外，其余归档均为 .gz（compress + delaycompress 生效）"
else
    bad "有 ${uncompressed_old} 份历史归档未压缩"
fi
if [[ -n $newest && $newest != *.gz ]]; then
    printf '    最新归档暂未压缩（delaycompress 允许）：%s\n' "$(basename "$newest")"
elif [[ -n $newest ]]; then
    printf '    最新归档已压缩：%s\n' "$(basename "$newest")"
fi

# 断言 4：保留日期集合 = 今天、今天-1 … 今天-6（7 天窗口，按日期判断而不是个数）
expected_dates=""
for i in $(seq 0 6); do expected_dates+="$(date -d "-${i} day" +%Y%m%d)"$'\n'; done
expected_dates=$(printf '%s' "$expected_dates" | sort -u)
actual_dates=$(ls -1 "$LOGDIR"/access.log-* 2>/dev/null | sed 's#.*/access.log-##; s#\.gz$##' | sort -u)
if [[ $actual_dates == "$expected_dates" ]]; then
    ok "保留日期集合 = $(date -d '-6 day' +%Y%m%d)..$(date +%Y%m%d)（7 天窗口）"
else
    bad "保留日期集合与 7 天窗口不符"
    printf '      期望：%s\n      实际：%s\n' \
        "$(printf '%s' "$expected_dates" | tr '\n' ' ')" "$(printf '%s' "$actual_dates" | tr '\n' ' ')"
fi

# 断言 5：仓库里的真实日志没被碰过 —— 比对 sha256，不是只看文件还在
if [[ -f $REPO_LOG ]]; then
    after_sha=$(sha256sum "$REPO_LOG" | awk '{print $1}')
    if [[ $after_sha == "$BEFORE_SHA" ]]; then
        ok "仓库 data/logs/access.log 校验和未变（sha256 ${after_sha:0:12}…）"
    else
        bad "仓库 data/logs/access.log 被改动：${BEFORE_SHA:0:12}… → ${after_sha:0:12}…"
    fi
else
    printf '    跳过校验和比对：仓库没有 data/logs/access.log\n'
fi

printf '\n==> 汇总：通过 %d 项，失败 %d 项\n' "$PASS" "$FAIL"
(( FAIL == 0 )) || exit 1
printf '\033[32m日志轮转验证通过：按天归档、保留 7 天、自动压缩\033[0m\n'
