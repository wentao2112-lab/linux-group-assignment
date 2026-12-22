#!/usr/bin/env bash
# =============================================================================
# tests/verify-container-log-archive.sh —— 容器日志按日归档 + 7 天保留的边界验证（Issue #19）
#
# 全程在临时目录演练，不碰仓库里的真实归档，也不需要 Docker：
#   1) 构造 web / db 两个服务 11 天（today-10 … today）的归档 + 无关文件；
#   2) 用真实的 scripts/archive-container-logs.sh --prune-only 做清理；
#   3) 校验保留窗口（today-6 … today）、最早保留日的前一天被删、缺一天不移动窗口；
#   4) 同一天重复归档不堆积（用假 docker 桩导出同一个日期两次）；
#   5) 无关文件、嵌套目录（out/build-logs）不被删；
#   6) 参数校验（非法日期 / 非法 --days）。
#
# 用法：./tests/verify-container-log-archive.sh [--keep]
# 退出码：0 通过；1 失败；2 参数错误；3 缺依赖
# =============================================================================
set -uo pipefail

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

[[ -f scripts/archive-container-logs.sh ]] || { printf '缺少 scripts/archive-container-logs.sh\n' >&2; exit 3; }

WORK=$(mktemp -d -t logops-archive.XXXXXX)
OUT="$WORK/archive"
FAKEBIN="$WORK/bin"
cleanup() {
    if (( KEEP )); then
        printf '\n==> 现场已保留（--keep），可截图：%s\n' "$WORK"
    else
        rm -rf -- "$WORK"
    fi
}
trap cleanup EXIT

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n' "$*"; }

TODAY="2026-12-20"
day() { date -d "$TODAY -$1 day" +%Y%m%d; }

printf '==> 构造数据：web / db 各 %s 前 10 天到当天的归档（共 11 天）\n' "$TODAY"
mkdir -p "$OUT/web" "$OUT/db"
for off in $(seq 0 10); do
    d=$(day "$off")
    printf 'web archive %s\n' "$d" > "$OUT/web/web-$d.log"
    printf 'db archive %s\n'  "$d" > "$OUT/db/db-$d.log"
done

# 缺一天：web 少 today-3 这一天
MISSING=$(day 3)
rm -f "$OUT/web/web-$MISSING.log"

# 无关文件：不应被清理
mkdir -p "$OUT/web/build-logs" "$OUT/web/drill"
printf 'unrelated\n' > "$OUT/web/build-logs/old.log"
printf 'unrelated\n' > "$OUT/web/drill/probe.txt"
printf 'unrelated\n' > "$OUT/web/web-notes.log"
printf 'unrelated\n' > "$OUT/web/other.log"
printf '{"x":1}\n'  > "$OUT/db/summary.json"
printf 'unrelated\n' > "$WORK/outside.log"

printf '    清理前 web：%s 个文件，db：%s 个文件\n' \
    "$(ls -1 "$OUT/web" | wc -l | tr -d ' ')" "$(ls -1 "$OUT/db" | wc -l | tr -d ' ')"

# ---------------------------------------------------------------- 1) 清理
printf '==> 执行清理（--prune-only，--today %s --days 7）\n' "$TODAY"
if bash scripts/archive-container-logs.sh --prune-only --today "$TODAY" --days 7 --out "$OUT" >"$WORK/prune1.log" 2>&1; then
    ok "清理命令退出码 0"
else
    bad "清理命令失败（见 $WORK/prune1.log）"
fi
sed 's/^/      /' "$WORK/prune1.log"

EARLIEST=$(day 6)      # 窗口内最早应保留日
BEFORE=$(day 7)        # 最早保留日的前一天 → 应删除
LATEST=$(day 0)        # 最新一天

printf '==> 保留窗口断言（窗口 %s .. %s）\n' "$EARLIEST" "$LATEST"

# 2) 最早应保留日仍在
for svc in web db; do
    if [[ -f "$OUT/$svc/$svc-$EARLIEST.log" ]]; then ok "$svc 最早保留日 $EARLIEST 仍在"; else bad "$svc 最早保留日 $EARLIEST 被误删"; fi
done

# 3) 最早保留日的前一天已删
for svc in web db; do
    if [[ ! -e "$OUT/$svc/$svc-$BEFORE.log" ]]; then ok "$svc 前一天 $BEFORE 已清理"; else bad "$svc 前一天 $BEFORE 仍存在"; fi
done

# 4) 最新一天仍在
for svc in web db; do
    if [[ -f "$OUT/$svc/$svc-$LATEST.log" ]]; then ok "$svc 最新一天 $LATEST 仍在"; else bad "$svc 最新一天 $LATEST 丢失"; fi
done

# 5) 缺一天不移动窗口：web 缺 today-3，但 today-6 必须还在（按日期判断，不是按个数）
if [[ ! -e "$OUT/web/web-$MISSING.log" && -f "$OUT/web/web-$EARLIEST.log" ]]; then
    ok "缺一天（$MISSING）不移动保留窗口：仍保留到 $EARLIEST"
else
    bad "缺一天后窗口被错误移动"
fi

# 6) 窗口内日期文件数（只看 <svc>-YYYYMMDD.log，不能把 web-notes.log 之类的无关文件算进来）
count_dated() { ls -1 "$1" 2>/dev/null | grep -Ec "^$2-[0-9]{8}\.log(\.gz)?$" || true; }
db_count=$(count_dated "$OUT/db" db)
web_count=$(count_dated "$OUT/web" web)
if [[ $db_count == 7 ]]; then ok "db 保留 7 个日期文件"; else bad "db 保留 $db_count 个，期望 7"; fi
if [[ $web_count == 6 ]]; then ok "web 保留 6 个日期文件（缺 $MISSING）"; else bad "web 保留 $web_count 个，期望 6"; fi

# 7) 无关文件保护
for f in "$OUT/web/build-logs/old.log" "$OUT/web/drill/probe.txt" "$OUT/web/web-notes.log" \
         "$OUT/web/other.log" "$OUT/db/summary.json" "$WORK/outside.log"; do
    if [[ -f $f ]]; then ok "无关文件未被删：${f#$WORK/}"; else bad "无关文件被误删：${f#$WORK/}"; fi
done

# 8) 重复清理幂等
bash scripts/archive-container-logs.sh --prune-only --today "$TODAY" --days 7 --out "$OUT" >"$WORK/prune2.log" 2>&1
ls -1 "$OUT"/web/* "$OUT"/db/* 2>/dev/null | sort > "$WORK/after2.txt"
printf '  （第二次清理后文件清单见 %s）\n' "$WORK/after2.txt"
if [[ $(grep -c '清理过期归档' "$WORK/prune2.log" || true) == 0 ]]; then
    ok "重复清理无新删除（幂等）"
else
    bad "重复清理仍有删除动作"
fi

# ---------------------------------------------------------------- 2) 同日重跑不堆积（假 docker 桩）
printf '==> 同日重复归档（假 docker 桩，导出 %s 两次）\n' "$TODAY"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/docker" <<'EOS'
#!/usr/bin/env bash
case "${1:-}" in
    info)  exit 0 ;;
    inspect) printf '/logops-%s\n' "${@: -1}"; exit 0 ;;
    logs)
        # 固定输出，证明「同一天重复执行写回同一个文件」
        printf '2026-12-20T00:00:01.000000000Z marker-%s\n' "${@: -1}"
        exit 0 ;;
    *) exit 0 ;;
esac
EOS
chmod +x "$FAKEBIN/docker"
PATH="$FAKEBIN:$PATH" bash scripts/archive-container-logs.sh --date "$TODAY" --today "$TODAY" --days 7 --out "$OUT" >"$WORK/run-a.log" 2>&1 || true
SAME_FILE="$OUT/web/web-${TODAY//-/}.log"
first_lines=$(wc -l < "$SAME_FILE" | tr -d ' ')
first_files=$(count_dated "$OUT/web" web)
first_db=$(count_dated "$OUT/db" db)
PATH="$FAKEBIN:$PATH" bash scripts/archive-container-logs.sh --date "$TODAY" --today "$TODAY" --days 7 --out "$OUT" >"$WORK/run-b.log" 2>&1 || true
second_lines=$(wc -l < "$SAME_FILE" | tr -d ' ')
second_files=$(count_dated "$OUT/web" web)
second_db=$(count_dated "$OUT/db" db)
if [[ $first_lines == 1 && $second_lines == 1 ]]; then
    ok "同日重跑写回同一个文件（行数仍为 1，没有追加/重复）"
else
    bad "同日重跑行数异常：$first_lines → $second_lines"
fi
if [[ $first_files == $second_files && $first_db == $second_db ]]; then
    ok "同日重跑没有新增日期文件（web $first_files / db $first_db 不变）"
else
    bad "同日重跑文件数变化：web $first_files→$second_files，db $first_db→$second_db"
fi

# ---------------------------------------------------------------- 3) cron 安装幂等（假 crontab 桩）
printf '==> crontab 安装/卸载幂等（假 crontab 桩）\n'
cat > "$FAKEBIN/crontab" <<EOS
#!/usr/bin/env bash
STORE="$WORK/crontab.txt"
if [[ "\${1:-}" == "-l" ]]; then
    if [[ -f "\$STORE" ]]; then cat "\$STORE"; exit 0; else echo "no crontab for user" >&2; exit 1; fi
fi
if [[ "\${1:-}" == "-" ]]; then cat > "\$STORE"; exit 0; fi
exit 0
EOS
chmod +x "$FAKEBIN/crontab"
printf '0 3 * * * echo keep-me\n' > "$WORK/crontab.txt"
PATH="$FAKEBIN:$PATH" bash scripts/install-container-log-archive.sh >"$WORK/cron-a.log" 2>&1
PATH="$FAKEBIN:$PATH" bash scripts/install-container-log-archive.sh >"$WORK/cron-b.log" 2>&1
blocks=$(grep -c '^# logops-container-logs BEGIN$' "$WORK/crontab.txt" || true)
tasks=$(grep -c 'archive-container-logs.sh' "$WORK/crontab.txt" || true)
if [[ $blocks == 1 && $tasks == 1 ]]; then
    ok "重复安装只保留 1 个归档任务块（BEGIN 1 个，任务行 1 行）"
else
    bad "重复安装后出现重复任务：BEGIN $blocks，任务行 $tasks"
fi
if grep -q '^0 3 \* \* \* echo keep-me$' "$WORK/crontab.txt"; then
    ok "安装没有破坏 crontab 里原有的其它任务"
else
    bad "安装丢失了原有任务"
fi
if grep -q '^10 0 \* \* \* cd ' "$WORK/crontab.txt"; then
    ok "默认周期为每天 10 0（00:10）"
else
    bad "默认 cron 周期不正确"
fi
PATH="$FAKEBIN:$PATH" bash scripts/install-container-log-archive.sh --cron-expr '*/1 * * * *' >"$WORK/cron-c.log" 2>&1
if [[ $(grep -c '^\*/1 \* \* \* \* cd ' "$WORK/crontab.txt" || true) == 1 && $(grep -c '^# logops-container-logs BEGIN$' "$WORK/crontab.txt") == 1 ]]; then
    ok "缩短周期（*/1）替换旧周期，不新增任务块"
else
    bad "缩短周期后任务块数量异常"
fi
PATH="$FAKEBIN:$PATH" bash scripts/install-container-log-archive.sh --uninstall >"$WORK/cron-d.log" 2>&1
if [[ $(grep -c '^# logops-container-logs BEGIN$' "$WORK/crontab.txt" || true) == 0 ]] && grep -q '^0 3 \* \* \* echo keep-me$' "$WORK/crontab.txt"; then
    ok "--uninstall 移除归档任务且保留其它任务"
else
    bad "--uninstall 结果异常"
fi

# 4) 参数校验
printf '==> 参数校验\n'
bash scripts/archive-container-logs.sh --prune-only --today 2026-13-40 --out "$OUT" >/dev/null 2>&1
[[ $? == 2 ]] && ok "非法日期返回 2" || bad "非法日期未返回 2"
bash scripts/archive-container-logs.sh --prune-only --today "$TODAY" --days 0 --out "$OUT" >/dev/null 2>&1
[[ $? == 2 ]] && ok "非法 --days 返回 2" || bad "非法 --days 未返回 2"
bash scripts/archive-container-logs.sh --help >/dev/null 2>&1
[[ $? == 0 ]] && ok "--help 返回 0" || bad "--help 未返回 0"

printf '\n==> 汇总：通过 %d 项，失败 %d 项\n' "$PASS" "$FAIL"
(( FAIL == 0 )) || exit 1
printf '\033[32m容器日志归档验证通过：按天归档、7 天窗口、边界与保护用例\033[0m\n'
