#!/usr/bin/env bash
# =============================================================================
# scripts/archive-container-logs.sh —— Web / DB 容器日志按日归档 + 过期清理（Issue #19）
#
# 日志来源（**只读**，不改写 Docker 管理的 json-file 日志文件）：
#   web  → `docker logs logops-web`（nginx access/error 走 stdout/stderr）
#   db   → `docker logs logops-db` （MariaDB 错误日志走 stderr）
#   两个容器仍由 compose 的 json-file 驱动限制容量（max-size=10m, max-file=3）。
#
# 归档路径（默认，相对仓库根）：
#   data/logs/archive/web/web-YYYYMMDD.log
#   data/logs/archive/db/db-YYYYMMDD.log
#   每个文件的行首带 RFC3339 时间戳（docker logs --timestamps），便于人工核对日期范围。
#
# 保留窗口：最近 N 天（默认 7），含基准日今天：
#   today-(N-1) … today  —— 早于 today-(N-1) 的归档被删除；窗口内缺哪一天就是哪一天，
#   不按文件个数滚动（缺一天不会把更早的文件多留一天）。
#   只匹配 <service>-<YYYYMMDD>.log(.gz)，其它文件（build-logs、样本日志等）一律不动。
#
# 用法：
#   ./scripts/archive-container-logs.sh                  # 归档昨天并清理过期归档
#   ./scripts/archive-container-logs.sh --date 2026-12-19
#   ./scripts/archive-container-logs.sh --out /tmp/x --today 2026-12-20 --days 7
#   ./scripts/archive-container-logs.sh --prune-only     # 只清理（测试/排障用）
#   ./scripts/archive-container-logs.sh --dry-run        # 只打印将做什么
# 退出码：0 成功；1 归档失败（某个容器）；2 参数错误；3 缺少依赖
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$SCRIPT_DIR"

PROG=${0##*/}
OUT_DIR="data/logs/archive"
DAYS=7
ARCHIVE_DATE=""
TODAY=""
SERVICES="web db"
DO_ARCHIVE=1
DO_PRUNE=1
DRY_RUN=0

usage() {
    cat <<'EOF'
用法: scripts/archive-container-logs.sh [选项]

  --date <YYYY-MM-DD>   归档哪一天（默认：昨天，本地时区）
  --today <YYYY-MM-DD>  保留窗口的基准日（默认：今天，本地时区）
  --days <N>            保留天数，含基准日（默认 7）
  -o, --out <目录>      归档根目录（默认 data/logs/archive）
  -s, --services "<名>" 服务列表，空格分隔（默认 "web db"）
  --prune-only          只做过期清理，不导出日志
  --archive-only        只导出日志，不做过期清理
  --dry-run             只打印将要执行的动作
  -h, --help            显示本帮助

日志来源：docker logs logops-web / logops-db（只读，不修改 Docker 的日志文件）。
归档文件：<out>/<服务>/<服务>-YYYYMMDD.log（每天一个文件，同日重跑覆盖同一个文件，不堆积）。
保留窗口：today-(N-1) .. today；按日期判断，不按文件个数。
EOF
}

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
warn() { printf '[%s] WARN: %s\n' "$(date '+%F %T')" "$*" >&2; }
die() { local rc=$1; shift; printf '[%s] ERROR: %s\n' "$(date '+%F %T')" "$*" >&2; exit "$rc"; }

valid_date() {
    [[ $1 =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
    [[ $(date -d "$1" '+%F' 2>/dev/null || true) == "$1" ]]
}

while (( $# )); do
    case "$1" in
        --date)       [[ $# -ge 2 ]] || { usage >&2; exit 2; }; ARCHIVE_DATE=$2; shift 2 ;;
        --today)      [[ $# -ge 2 ]] || { usage >&2; exit 2; }; TODAY=$2; shift 2 ;;
        --days)       [[ $# -ge 2 ]] || { usage >&2; exit 2; }; DAYS=$2; shift 2 ;;
        -o|--out)     [[ $# -ge 2 ]] || { usage >&2; exit 2; }; OUT_DIR=$2; shift 2 ;;
        -s|--services) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; SERVICES=$2; shift 2 ;;
        --prune-only) DO_ARCHIVE=0; shift ;;
        --archive-only) DO_PRUNE=0; shift ;;
        --dry-run)    DRY_RUN=1; shift ;;
        -h|--help)    usage; exit 0 ;;
        *) printf '%s: 未知选项 %s\n' "$PROG" "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ -n $TODAY ]] || TODAY=$(date '+%F')
valid_date "$TODAY" || { printf '%s: --today 不是合法日期: %s\n' "$PROG" "$TODAY" >&2; exit 2; }
[[ -n $ARCHIVE_DATE ]] || ARCHIVE_DATE=$(date -d "$TODAY -1 day" '+%F')
valid_date "$ARCHIVE_DATE" || { printf '%s: --date 不是合法日期: %s\n' "$PROG" "$ARCHIVE_DATE" >&2; exit 2; }
[[ $DAYS =~ ^[0-9]+$ ]] && (( DAYS >= 1 )) || { printf '%s: --days 必须是 >=1 的整数\n' "$PROG" >&2; exit 2; }
for s in $SERVICES; do
    case "$s" in web|db) ;; *) printf '%s: --services 只支持 web / db，收到 %s\n' "$PROG" "$s" >&2; exit 2 ;; esac
done
[[ -n $SERVICES ]] || { printf '%s: --services 不能为空\n' "$PROG" >&2; exit 2; }

if (( DO_ARCHIVE )); then
    command -v docker >/dev/null 2>&1 || die 3 "缺少依赖: docker"
    docker info >/dev/null 2>&1 || die 3 "无法连接 Docker daemon"
fi
command -v date >/dev/null 2>&1 || die 3 "缺少依赖: date"

archive_one() {
    local svc=$1
    local container="logops-$svc"
    local compact=${ARCHIVE_DATE//-/}
    local dest_dir="$OUT_DIR/$svc"
    local dest="$dest_dir/${svc}-${compact}.log"
    local start_epoch end_epoch tmp

    start_epoch=$(date -d "$ARCHIVE_DATE 00:00:00" '+%s')
    end_epoch=$(( start_epoch + 86400 ))

    if ! docker inspect --format '{{.Name}}' "$container" >/dev/null 2>&1; then
        warn "跳过 $svc：容器 $container 不存在"
        return 1
    fi

    if (( DRY_RUN )); then
        log "[dry-run] docker logs --since $ARCHIVE_DATE.. → $dest"
        return 0
    fi

    mkdir -p "$dest_dir"
    tmp=$(mktemp "${dest}.tmp.XXXXXX")
    # 注意：`docker logs` 把容器的 stdout 写到自己 stdout、容器的 stderr 写到自己 stderr。
    # MariaDB 的错误日志走 stderr，所以必须 2>&1 一起收；失败时整份丢弃，不落半截文件。
    if ! docker logs --timestamps --since "$start_epoch" --until "$end_epoch" "$container" >"$tmp" 2>&1; then
        rm -f -- "$tmp"
        warn "docker logs $container 执行失败"
        return 1
    fi
    if [[ ! -s $tmp ]]; then
        rm -f -- "$tmp"
        log "$svc $ARCHIVE_DATE 无日志输出（不生成空归档）"
        return 0
    fi
    mv -f -- "$tmp" "$dest"
    log "归档 $svc $ARCHIVE_DATE → $dest（$(wc -l < "$dest" | tr -d ' ') 行）"
}

prune_old() {
    local cutoff_compact today_compact svc dir f base day
    cutoff_compact=$(date -d "$TODAY -$(($DAYS - 1)) day" '+%Y%m%d')
    today_compact=$(date -d "$TODAY" '+%Y%m%d')
    log "保留窗口（$DAYS 天，含基准日）：$cutoff_compact .. $today_compact"

    for svc in $SERVICES; do
        dir="$OUT_DIR/$svc"
        [[ -d $dir ]] || continue
        for f in "$dir"/*; do
            [[ -f $f ]] || continue
            base=$(basename -- "$f")
            if [[ $base =~ ^${svc}-([0-9]{8})\.log(\.gz)?$ ]]; then
                day=${BASH_REMATCH[1]}
                if (( 10#$day < 10#$cutoff_compact )); then
                    if (( DRY_RUN )); then
                        log "[dry-run] 清理过期归档 $f"
                    else
                        rm -f -- "$f"
                        log "清理过期归档 $f"
                    fi
                fi
            fi
        done
    done
}

rc=0
if (( DO_ARCHIVE )); then
    for s in $SERVICES; do
        archive_one "$s" || rc=1
    done
fi
if (( DO_PRUNE )); then
    prune_old
fi
exit "$rc"
