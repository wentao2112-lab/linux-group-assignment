#!/usr/bin/env bash
# =============================================================================
# backup.sh —— logops 全量备份与恢复入口（选做③：数据库备份与恢复）
#
# 设计要点（答辩时按这四条讲）：
#   1. 一个入口两种动作：不带参数=备份，--restore=恢复，--list/--verify 只读查看
#   2. 备份是「自校验」的：归档内含 MANIFEST.txt + SHA256SUMS + 行数快照，
#      恢复前先校验、恢复后再比对行数，绝不出现「静默成功」
#   3. 恢复前自动做一次安全备份（可回退），并且不是交互式终端时必须 --yes
#   4. 幂等 + 可被 cron 调用：flock 防并发、绝对路径、输出可重定向、退出码明确
#
# 退出码：0 成功 / 1 运行失败 / 2 参数错误 / 3 依赖或环境缺失 / 4 归档校验失败
# =============================================================================
set -euo pipefail

# ----------------------------------------------------------------- 全局常量 --
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
readonly SCRIPT_DIR
cd "$SCRIPT_DIR"

PROG=${0##*/}
readonly VERSION="1.0.0"

# ----------------------------------------------------------------- 运行状态 --
BACKUP_ROOT="$SCRIPT_DIR/backups"
KEEP=""
KEEP_FROM_CLI=0
SCOPE="all"
DB_NAME_OVERRIDE=""
INCLUDE_ENV=0
VERBOSE=0
ACTION="backup"
RESTORE_ARCHIVE=""
VERIFY_ARCHIVE=""
ASSUME_YES=0
SKIP_SAFETY=0
NO_PRUNE=0

WORK_DIR=""
LOCK_FILE=""
ENV_LOADED=0

DB_NAME=""
DB_USER=""
DB_PASSWORD=""
DB_ROOT_PASSWORD=""
WEB_IMAGE_TAG="1.0"

# ------------------------------------------------------------------ 输出风格 --
if [[ -t 1 ]]; then
    C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
    C_RED=""; C_GRN=""; C_YEL=""; C_DIM=""; C_OFF=""
fi

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*"; }
ok()   { printf '[%s] %s✓%s %s\n' "$(date '+%F %T')" "$C_GRN" "$C_OFF" "$*"; }
warn() { printf '[%s] %s警告:%s %s\n' "$(date '+%F %T')" "$C_YEL" "$C_OFF" "$*" >&2; }
vlog() { if (( VERBOSE )); then printf '[%s] %s· %s%s\n' "$(date '+%F %T')" "$C_DIM" "$*" "$C_OFF"; fi; }
die()  { local rc=$1; shift; printf '[%s] %s错误:%s %s\n' "$(date '+%F %T')" "$C_RED" "$C_OFF" "$*" >&2; exit "$rc"; }

cleanup() {
    if [[ -n ${WORK_DIR:-} && -d ${WORK_DIR:-} ]]; then
        rm -rf -- "$WORK_DIR"
    fi
}
trap cleanup EXIT

# ---------------------------------------------------------------------- 帮助 --
usage_text() {
    cat <<'EOF'
NAME
    backup.sh —— logops 的一键备份 / 恢复（数据库 + 日志 + 报告）

SYNOPSIS
    ./backup.sh [选项]                       # 备份（默认动作）
    ./backup.sh --restore <归档> [--yes]     # 恢复
    ./backup.sh --list                       # 列出已有备份
    ./backup.sh --verify <归档>              # 只校验归档，不动数据

OPTIONS
    -h, --help              显示本帮助并退出
    -V, --version           显示版本
    -s, --scope <范围>      备份范围：all（默认）| db | files
    -o, --out <目录>        归档输出目录（默认 ./backups）
    -k, --keep <份数>       只保留最近 N 份（默认取 .env 的 BACKUP_KEEP，再默认 7）
    -n, --db-name <库名>    指定要备份的数据库（默认取 .env 的 DB_NAME）
        --include-env       把 .env 一起打包（含明文口令，默认不打包）
    -r, --restore <归档>    从归档恢复（会先做安全备份）
    -l, --list              列出 ./backups 下的归档（名称/大小/时间）
        --verify <归档>     校验归档完整性（sha256 + 成员校验和 + tar 结构）
    -y, --yes               非交互确认（cron / 管道里恢复必须带）
        --no-safety         恢复前不做安全备份（默认会做，用于失败回退）
        --no-prune          备份后不清理旧归档
    -v, --verbose           打印更多过程信息

EXIT CODES
    0  成功
    1  运行失败（容器没起、导出失败、恢复后校验不通过等）
    2  参数错误（未知选项、范围非法、缺参数）
    3  环境缺失（docker / docker compose / .env / 口令占位值未替换）
    4  归档校验失败（文件不存在、sha256 不符、缺少 MANIFEST）

EXAMPLES
    # 日常全量备份（可放 cron，输出重定向到日志）
    ./backup.sh >> backups/backup.log 2>&1

    # 只备份数据库，只留最近 3 份
    ./backup.sh --scope db --keep 3

    # 看看有哪些备份
    ./backup.sh --list

    # 恢复（先校验、自动安全备份、再恢复并核对行数）
    ./backup.sh --restore backups/logops-all-20261126-101500.tar.gz --yes

    # 演练用：备份测试库
    ./backup.sh --scope db --db-name logops_drill --out backups/drill

BACKUP CONTENT
    MANIFEST.txt     元信息：时间、主机、范围、库名、git 版本、镜像 ID
    SHA256SUMS       每个成员的校验和（恢复前必须能通过）
    counts.txt       各表行数 + 文件数快照（恢复后逐项比对）
    db/<库名>.sql.gz mariadb-dump 逻辑备份（--single-transaction，不锁表）
    files.tar.gz     data/logs 与 out（原始日志与历史报告）
    env.tar.gz       仅 --include-env 时存在

NOTES
    · 归档与 .sha256 伴随文件权限 600，目录 700：里面有业务数据，别到处放
    · 恢复不删库、不加 DROP DATABASE；导出时带 --add-drop-table，逐表替换
    · 恢复后如果想立刻在浏览器看到新报告，不需要重启容器（bind mount 实时生效）
EOF
}

usage() {
    local code=${1:-0}
    if (( code == 0 )); then usage_text; else usage_text >&2; fi
    exit "$code"
}

# ------------------------------------------------------------------ 参数解析 --
parse_args() {
    while (( $# )); do
        case "$1" in
            -h|--help)      usage 0 ;;
            -V|--version)   printf '%s %s\n' "$PROG" "$VERSION"; exit 0 ;;

            -s|--scope)
                [[ $# -ge 2 ]] || usage 2
                SCOPE=$2; shift 2 ;;
            -o|--out)
                [[ $# -ge 2 ]] || usage 2
                BACKUP_ROOT=$2; shift 2 ;;
            -k|--keep)
                [[ $# -ge 2 ]] || usage 2
                KEEP=$2; KEEP_FROM_CLI=1; shift 2 ;;
            -n|--db-name)
                [[ $# -ge 2 ]] || usage 2
                DB_NAME_OVERRIDE=$2; shift 2 ;;
            --include-env)  INCLUDE_ENV=1; shift ;;
            -r|--restore)
                [[ $# -ge 2 ]] || usage 2
                ACTION="restore"; RESTORE_ARCHIVE=$2; shift 2 ;;
            -l|--list)      ACTION="list"; shift ;;
            --verify)
                [[ $# -ge 2 ]] || usage 2
                ACTION="verify"; VERIFY_ARCHIVE=$2; shift 2 ;;
            -y|--yes)       ASSUME_YES=1; shift ;;
            --no-safety)    SKIP_SAFETY=1; shift ;;
            --no-prune)     NO_PRUNE=1; shift ;;
            -v|--verbose)   VERBOSE=1; shift ;;
            --)             shift; break ;;
            -*)             printf '%s: 未知选项 %s\n' "$PROG" "$1" >&2; usage 2 ;;
            *)              printf '%s: 多余的参数 %s\n' "$PROG" "$1" >&2; usage 2 ;;
        esac
    done

    case "$SCOPE" in
        all|db|files) ;;
        *) printf '%s: --scope 只能是 all|db|files，收到 %s\n' "$PROG" "$SCOPE" >&2; usage 2 ;;
    esac

    if [[ -n $KEEP ]]; then
        [[ $KEEP =~ ^[0-9]+$ ]] && (( KEEP >= 1 )) \
            || { printf '%s: --keep 必须是 >=1 的整数，收到 %s\n' "$PROG" "$KEEP" >&2; usage 2; }
    fi

    # 库名会拼进 SQL（反引号包裹）与 CONNECT 参数：只允许最保守的字符集
    if [[ -n $DB_NAME_OVERRIDE && ! $DB_NAME_OVERRIDE =~ ^[A-Za-z0-9_]+$ ]]; then
        printf '%s: --db-name 只能包含字母/数字/下划线，收到 %s\n' "$PROG" "$DB_NAME_OVERRIDE" >&2
        usage 2
    fi
}

# ------------------------------------------------------------ 依赖与环境解析 --
need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die 3 "缺少依赖命令：$1（请先安装）"
}

require_compose() {
    need_cmd docker
    need_cmd tar
    need_cmd gzip
    need_cmd sha256sum
    docker compose version >/dev/null 2>&1 \
        || die 3 "当前 docker 没有 compose 子命令（需要 Docker 24 + Compose v2）"
}

# 安全解析 .env：不 source、不执行里面的任何内容，只按 KEY=VALUE 取值。
env_get() {
    local key=$1 line val=""
    line=$(grep -m1 -E "^[[:space:]]*${key}[[:space:]]*=" .env 2>/dev/null || true)
    [[ -n $line ]] || { printf ''; return 0; }
    val=${line#*=}
    val=${val%$'\r'}
    val=${val#\"}; val=${val%\"}
    val=${val#\'}; val=${val%\'}
    printf '%s' "$val"
}

load_env() {
    (( ENV_LOADED )) && return 0
    [[ -f .env ]] || die 3 ".env 不存在：请先执行 ./init.sh（M1），或手动 cp .env.example .env 后填写口令"
    DB_NAME=$(env_get DB_NAME);        DB_NAME=${DB_NAME:-logops}
    DB_USER=$(env_get DB_USER);        DB_USER=${DB_USER:-logops}
    DB_PASSWORD=$(env_get DB_PASSWORD)
    DB_ROOT_PASSWORD=$(env_get DB_ROOT_PASSWORD)
    WEB_IMAGE_TAG=$(env_get WEB_IMAGE_TAG); WEB_IMAGE_TAG=${WEB_IMAGE_TAG:-1.0}
    if (( ! KEEP_FROM_CLI )); then
        local k; k=$(env_get BACKUP_KEEP)
        if [[ $k =~ ^[0-9]+$ ]] && (( k >= 1 )); then KEEP=$k; fi
    fi
    [[ -n $KEEP ]] || KEEP=7
    ENV_LOADED=1
}

assert_secret() {
    local name=$1 val=$2
    [[ -n $val ]] || die 3 "$name 未在 .env 中设置"
    if [[ $val == *__CHANGE_ME__* || $val == replace-me ]]; then
        die 3 "$name 还是占位值（__CHANGE_ME__ / replace-me）：请先执行 ./init.sh 生成随机口令"
    fi
}

# docker compose 的薄封装：与 deploy.sh / Makefile / check.sh 用同一套标志
# （项目名 + 项目目录 + 绝对 compose 文件路径），保证操作的是同一个 Compose 项目。
dc() {
    local args=()
    local pn cf
    pn=$(env_get COMPOSE_PROJECT_NAME 2>/dev/null || true)
    cf=$(env_get COMPOSE_FILE 2>/dev/null || true)
    [[ -n $pn ]] && args+=(--project-name "$pn")
    if [[ -n $cf ]]; then
        [[ $cf = /* ]] || cf="$SCRIPT_DIR/$cf"
        args+=(--project-directory "$SCRIPT_DIR" -f "$cf")
    fi
    docker compose "${args[@]}" "$@"
}

# 容器在跑但 `compose ps` 看不到时，给出可执行的诊断：
#   · 容器属于另一个 Compose 项目（compose.yml 固定了 container_name，不能共用）；
#   · 容器不是由 Compose 创建（没有项目标签）；
#   · 同一个项目但容器只是没起来（提示状态与启动命令）。
diagnose_stack_not_visible() {
    local container=$1 state proj expecting
    state=$(docker inspect -f '{{.State.Status}}' "$container" 2>/dev/null || true)
    [[ -n $state ]] || return 0
    proj=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$container" 2>/dev/null || true)
    expecting=$(env_get COMPOSE_PROJECT_NAME)
    if [[ -n $proj && $proj == "$expecting" ]]; then
        [[ $state == running ]] || warn "容器 $container 状态为 $state（不是 running）。可执行 docker compose up -d，或 ./deploy.sh。"
        return 0
    fi
    if [[ -z $proj ]]; then
        warn "容器 $container 状态为 $state，但不是由 Compose 创建（没有 compose 项目标签）。"
    else
        warn "容器 $container 在运行（$state），但属于 Compose 项目 '$proj'，而 .env 配置的项目是 '$expecting'。"
    fi
    warn "修复：docker rm -f logops-web logops-db（数据在命名卷 logops_db_data 与宿主目录，不会丢）后重新 ./deploy.sh"
    warn "      或回到创建它的目录按旧项目名停掉：docker compose -p ${proj:-<旧项目名>} down"
}

need_stack_running() {
    local services
    services=$(dc ps --status running --services 2>/dev/null || true)
    if ! grep -qx 'db' <<< "$services"; then
        diagnose_stack_not_visible logops-db
        die 1 "db 服务未运行。先执行 docker compose up -d（或 ./deploy.sh）后重试"
    fi
}

# ------------------------------------------------------------------ SQL 执行 --
# db_sql <sql> [database]
db_sql() {
    local sql=$1 db=${2:-$DB_NAME}
    dc exec -T -e MYSQL_PWD="$DB_PASSWORD" db \
        mariadb -h 127.0.0.1 --protocol=TCP -u"$DB_USER" -N -B "$db" -e "$sql"
}

# db_root_sql <sql> [database]
db_root_sql() {
    local sql=$1 db=${2:-}
    if [[ -n $db ]]; then
        dc exec -T -e MYSQL_PWD="$DB_ROOT_PASSWORD" db \
            mariadb -h 127.0.0.1 --protocol=TCP -uroot -N -B "$db" -e "$sql"
    else
        dc exec -T -e MYSQL_PWD="$DB_ROOT_PASSWORD" db \
            mariadb -h 127.0.0.1 --protocol=TCP -uroot -N -B -e "$sql"
    fi
}

db_counts() {
    local db=${1:-$DB_NAME} tables t c
    tables=$(db_sql "SHOW TABLES" "$db" 2>/dev/null || true)
    [[ -n $tables ]] || return 0
    while IFS= read -r t; do
        [[ -n $t ]] || continue
        c=$(db_sql "SELECT COUNT(*) FROM \`$t\`" "$db" 2>/dev/null || printf 'N/A')
        printf '%s=%s\n' "$t" "$c"
    done <<< "$tables"
}

# --------------------------------------------------------------------- 加锁 --
acquire_lock() {
    LOCK_FILE="$BACKUP_ROOT/.backup.lock"
    if command -v flock >/dev/null 2>&1; then
        exec 9>"$LOCK_FILE"
        flock -n 9 || die 1 "已有另一个 backup.sh 在运行（锁：$LOCK_FILE）"
    else
        warn "系统没有 flock，跳过并发保护（cron 场景建议安装 util-linux）"
    fi
}

# ------------------------------------------------------------------- 小工具 --
now_iso() { date '+%Y-%m-%dT%H:%M:%S%:z'; }

git_rev() { git -C "$SCRIPT_DIR" rev-parse --short HEAD 2>/dev/null || printf 'unknown'; }

web_image_id() {
    docker image inspect "logops-web:${WEB_IMAGE_TAG}" --format '{{.Id}}' 2>/dev/null | cut -c1-19 \
        || printf 'unknown'
}

human_size() {
    local bytes=$1
    awk -v b="$bytes" 'BEGIN{ split("B KB MB GB",u," "); i=1; while (b>=1024 && i<4) { b/=1024; i++ } printf "%.1f%s", b, u[i] }'
}

manifest_get() {
    local key=$1 file=$2
    awk -F= -v k="$key" '$1==k { sub(/^[^=]*=/, ""); print; exit }' "$file"
}

# -------------------------------------------------------------------- 备份 --
prune_backups() {
    local keep=$1 list=() f
    (( NO_PRUNE )) && { vlog "指定了 --no-prune，保留全部归档"; return 0; }
    mapfile -t list < <(ls -1t "$BACKUP_ROOT"/logops-*.tar.gz 2>/dev/null || true)
    (( ${#list[@]} <= keep )) && return 0
    for f in "${list[@]:keep}"; do
        log "清理旧归档：$(basename "$f")"
        rm -f -- "$f" "$f.sha256"
    done
}

do_backup() {
    require_compose
    load_env

    local scope=$SCOPE
    local db_name=${DB_NAME_OVERRIDE:-$DB_NAME}
    local with_db=0 with_files=0
    [[ $scope == all || $scope == db ]] && with_db=1
    [[ $scope == all || $scope == files ]] && with_files=1

    if (( with_db )); then
        assert_secret DB_PASSWORD "$DB_PASSWORD"
        assert_secret DB_ROOT_PASSWORD "$DB_ROOT_PASSWORD"
        need_stack_running
    fi

    local stamp archive
    stamp=$(date +%Y%m%d-%H%M%S)
    mkdir -p "$BACKUP_ROOT"
    chmod 700 "$BACKUP_ROOT" 2>/dev/null || true
    acquire_lock

    archive="$BACKUP_ROOT/logops-${scope}-${stamp}.tar.gz"
    [[ -e $archive ]] && die 1 "归档已存在：$archive（同一秒内重复执行？）"

    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/logops-backup.XXXXXX")
    chmod 700 "$WORK_DIR"

    local started=$SECONDS
    log "开始备份：scope=$scope  db=$db_name  输出=$(basename "$archive")"

    # ---- ① 数据库逻辑备份 ----
    if (( with_db )); then
        mkdir -p "$WORK_DIR/db"
        local dump="$WORK_DIR/db/${db_name}.sql.gz"
        vlog "mariadb-dump ${db_name}（--single-transaction 不锁表）..."
        if ! dc exec -T -e MYSQL_PWD="$DB_PASSWORD" db \
                mariadb-dump -h 127.0.0.1 --protocol=TCP -u"$DB_USER" \
                    --single-transaction --quick --routines --triggers --events \
                    --default-character-set=utf8mb4 --add-drop-table \
                    "$db_name" | gzip -9 > "$dump"; then
            die 1 "数据库导出失败（先确认 db 健康：docker compose ps）"
        fi
        [[ -s $dump ]] || die 1 "数据库导出文件为空，已中止（不生成残缺归档）"
        gzip -t "$dump" || die 1 "导出文件 gzip 校验失败：$dump"
        db_counts "$db_name" > "$WORK_DIR/counts.txt"
        vlog "表行数：$(tr '\n' ' ' < "$WORK_DIR/counts.txt")"
        ok "数据库已导出（$(human_size "$(stat -c %s "$dump")")）"
    fi

    # ---- ② 日志与报告 ----
    if (( with_files )); then
        mkdir -p data/logs out
        vlog "打包 data/logs 与 out ..."
        tar -czf "$WORK_DIR/files.tar.gz" \
            --exclude='out/verify' \
            --exclude='*.sock' \
            data/logs out || die 1 "打包 data/logs、out 失败"
        gzip -t "$WORK_DIR/files.tar.gz" || die 1 "打包产物 gzip 校验失败"
        {
            printf 'logs_files=%s\n'  "$(find data/logs -type f 2>/dev/null | wc -l)"
            printf 'report_files=%s\n' "$(find out       -type f 2>/dev/null | wc -l)"
        } >> "$WORK_DIR/counts.txt"
        ok "日志与报告已打包"
    fi

    # ---- ③ 可选的 .env ----
    if (( INCLUDE_ENV )); then
        [[ -f .env ]] || die 3 ".env 不存在，无法 --include-env"
        tar -czf "$WORK_DIR/env.tar.gz" .env || die 1 "打包 .env 失败"
        chmod 600 "$WORK_DIR/env.tar.gz"
        warn "归档内含 .env（明文口令），请确认存放位置安全"
    fi

    # ---- ④ 清单 + 成员校验和 ----
    {
        printf 'format=logops-backup/1\n'
        printf 'tool_version=%s\n' "$VERSION"
        printf 'created_at=%s\n'   "$(now_iso)"
        printf 'host=%s\n'         "$(uname -n)"
        printf 'scope=%s\n'        "$scope"
        printf 'db_name=%s\n'      "$db_name"
        printf 'db_user=%s\n'      "$DB_USER"
        printf 'git_rev=%s\n'      "$(git_rev)"
        printf 'web_image=%s\n'    "$(web_image_id)"
        printf 'source_dir=%s\n'   "$SCRIPT_DIR"
    } > "$WORK_DIR/MANIFEST.txt"

    ( cd "$WORK_DIR" && find . -type f ! -name MANIFEST.txt ! -name SHA256SUMS -print0 \
        | sort -z | xargs -0 -r sha256sum > SHA256SUMS )
    [[ -s $WORK_DIR/SHA256SUMS ]] || die 1 "生成成员校验和失败"

    # ---- ⑤ 归档 ----
    tar -czf "$archive" -C "$WORK_DIR" . || die 1 "生成归档失败"
    ( cd "$BACKUP_ROOT" && sha256sum "$(basename "$archive")" > "$(basename "$archive").sha256" ) \
        || die 1 "生成归档校验和失败"
    chmod 600 "$archive" "$archive.sha256" 2>/dev/null || true

    prune_backups "$KEEP"

    local elapsed=$(( SECONDS - started ))
    ok "备份完成：$archive（$(human_size "$(stat -c %s "$archive")")，耗时 ${elapsed}s）"
    if [[ -f $WORK_DIR/counts.txt ]]; then
        printf '    数据快照：\n'
        sed 's/^/      /' "$WORK_DIR/counts.txt"
    fi
    printf 'ARCHIVE=%s\n' "$archive"      # 供其它脚本/CI 解析
}

# -------------------------------------------------------------------- 校验 --
# 两层校验，缺一不可：
#   外层 verify_outer  —— 证明整个 .tar.gz 没被改动（.sha256 伴随文件）
#   内层 verify_members —— 证明解出来的每个成员就是备份那一刻的内容（SHA256SUMS）
verify_outer() {
    local archive=$1
    [[ -f $archive ]] || die 4 "归档不存在：$archive"
    if [[ -f "$archive.sha256" ]]; then
        local name; name=$(basename "$archive")
        ( cd "$(dirname "$archive")" && sha256sum -c "$name.sha256" >/dev/null 2>&1 ) \
            || die 4 "归档整体 sha256 不匹配（文件被改动或传输损坏）：$archive"
        ok "整体 sha256 一致"
    else
        warn "归档没有 .sha256 伴随文件，跳过整体校验（无法证明未被改动）"
    fi
    tar -tzf "$archive" >/dev/null 2>&1 || die 4 "不是合法的 tar.gz：$archive"
    ok "tar 结构可读"
}

verify_members() {
    local dir=$1
    [[ -f $dir/MANIFEST.txt ]] || die 4 "缺少 MANIFEST.txt（不是 backup.sh 生成的归档）"
    [[ -f $dir/SHA256SUMS ]]   || die 4 "缺少 SHA256SUMS（归档不完整）"
    ( cd "$dir" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ) \
        || die 4 "成员校验和不一致（归档已损坏或被改动）"
    ok "成员校验和全部一致"
}

do_verify() {
    local archive=$1
    verify_outer "$archive"

    local tmp; tmp=$(mktemp -d "${TMPDIR:-/tmp}/logops-verify.XXXXXX")
    chmod 700 "$tmp"
    tar -xzf "$archive" -C "$tmp" || { rm -rf -- "$tmp"; die 4 "解包失败：$archive"; }

    verify_members "$tmp"

    printf '    范围=%s  库=%s  时间=%s\n' \
        "$(manifest_get scope "$tmp/MANIFEST.txt")" \
        "$(manifest_get db_name "$tmp/MANIFEST.txt")" \
        "$(manifest_get created_at "$tmp/MANIFEST.txt")"
    if [[ -f $tmp/counts.txt ]]; then
        printf '    数据快照：\n'; sed 's/^/      /' "$tmp/counts.txt"
    fi
    rm -rf -- "$tmp"
    ok "归档可用：$archive"
}

# -------------------------------------------------------------------- 列表 --
do_list() {
    local found=0 f
    printf '%-44s %8s  %s\n' '归档' '大小' '时间'
    while IFS= read -r f; do
        [[ -n $f ]] || continue
        found=1
        printf '%-44s %8s  %s\n' \
            "$(basename "$f")" \
            "$(human_size "$(stat -c %s "$f")")" \
            "$(date -r "$f" '+%F %T')"
    done < <(ls -1t "$BACKUP_ROOT"/logops-*.tar.gz 2>/dev/null || true)
    (( found )) || log "还没有任何归档（目录：$BACKUP_ROOT）"
}

# -------------------------------------------------------------------- 恢复 --
restore_db() {
    local dump=$1 target_db=$2
    local exists
    exists=$(db_root_sql "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='${target_db}'")

    if [[ $exists == "0" ]]; then
        log "目标数据库 $target_db 不存在，创建并授权给 $DB_USER"
        db_root_sql "CREATE DATABASE \`$target_db\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
        db_root_sql "GRANT ALL PRIVILEGES ON \`$target_db\`.* TO '$DB_USER'@'%'"
        db_root_sql "FLUSH PRIVILEGES"
    fi

    log "恢复数据库 $target_db（$(human_size "$(stat -c %s "$dump")")，--add-drop-table 逐表替换）..."
    if ! gzip -dc "$dump" | dc exec -T -e MYSQL_PWD="$DB_PASSWORD" db \
            mariadb -h 127.0.0.1 --protocol=TCP -u"$DB_USER" "$target_db"; then
        die 1 "数据库恢复失败（导出文件与库版本是否一致？先 ./backup.sh --verify 看看）"
    fi
    ok "数据库已恢复"
}

do_restore() {
    require_compose
    load_env
    assert_secret DB_PASSWORD "$DB_PASSWORD"
    assert_secret DB_ROOT_PASSWORD "$DB_ROOT_PASSWORD"

    local archive=${RESTORE_ARCHIVE}
    log "① 校验归档（整体 sha256 + tar 结构）..."
    verify_outer "$archive"

    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/logops-restore.XXXXXX")
    chmod 700 "$WORK_DIR"
    tar -xzf "$archive" -C "$WORK_DIR" || die 1 "解包失败：$archive"

    local manifest="$WORK_DIR/MANIFEST.txt"
    verify_members "$WORK_DIR"

    local m_scope m_db
    m_scope=$(manifest_get scope "$manifest")
    m_db=$(manifest_get db_name "$manifest")
    m_db=${m_db:-$DB_NAME}
    if [[ ! $m_db =~ ^[A-Za-z0-9_]+$ ]]; then
        die 4 "归档里的库名非法：$m_db"
    fi
    local target_db
    if [[ -n $DB_NAME_OVERRIDE ]]; then
        target_db=$DB_NAME_OVERRIDE
    else
        target_db=$m_db
    fi

    local dump=""
    dump=$(find "$WORK_DIR/db" -type f -name '*.sql.gz' -print -quit 2>/dev/null || true)

    # ---- 影响范围先讲清楚，再动手 ----
    printf '\n=========== 恢复计划 ===========\n'
    printf '归档      : %s\n' "$archive"
    printf '备份时间  : %s\n' "$(manifest_get created_at "$manifest")"
    printf '备份范围  : %s\n' "$m_scope"
    printf '源数据库  : %s\n' "$m_db"
    printf '目标数据库: %s   ← 会被覆盖\n' "$target_db"
    printf '文件目录  : data/logs、out  ← 会被覆盖\n'
    if [[ -f $WORK_DIR/counts.txt ]]; then
        printf '备份时快照:\n'; sed 's/^/    /' "$WORK_DIR/counts.txt"
    fi
    printf '===============================\n\n'

    if (( ! ASSUME_YES )); then
        [[ -t 0 ]] || die 2 "非交互环境执行恢复必须显式加 --yes"
        printf '确认按上面的计划恢复？[y/N] '
        local ans=""; read -r ans || ans=""
        case "$ans" in
            y|Y|yes|YES) ;;
            *) log "已取消，未改动任何数据"; exit 0 ;;
        esac
    fi

    # ---- 先备份当前状态，失败可回退 ----
    if (( SKIP_SAFETY )); then
        warn "已指定 --no-safety：本次恢复没有回退点"
    else
        log "恢复前安全备份当前状态 ..."
        if "$SCRIPT_DIR/backup.sh" --scope all --out "$BACKUP_ROOT/pre-restore" --no-prune; then
            ok "安全备份完成（$BACKUP_ROOT/pre-restore）"
        else
            warn "安全备份失败，继续恢复（请自行承担风险）"
        fi
    fi

    need_stack_running

    if [[ -n $dump ]]; then
        restore_db "$dump" "$target_db"
    else
        warn "归档里没有数据库备份（scope=$m_scope），跳过数据库"
    fi

    if [[ -f $WORK_DIR/files.tar.gz ]]; then
        log "恢复 data/logs 与 out ..."
        mkdir -p data/logs out
        tar -xzf "$WORK_DIR/files.tar.gz" -C "$SCRIPT_DIR" || die 1 "文件恢复失败"
        ok "日志与报告已恢复"
    fi

    # ---- 恢复后核对：行数必须与备份时一致 ----
    if [[ -f $WORK_DIR/counts.txt ]]; then
        log "恢复后核对（对照备份时的行数快照）..."
        local t expect got bad=0 checked=0
        while IFS='=' read -r t expect; do
            [[ -n $t ]] || continue
            case "$t" in logs_files|report_files) continue ;; esac
            got=$(db_sql "SELECT COUNT(*) FROM \`$t\`" "$target_db" 2>/dev/null || printf 'ERR')
            checked=$(( checked + 1 ))
            if [[ $got == "$expect" ]]; then
                ok "  $t：$got 行（与备份一致）"
            else
                warn "  $t：$got 行，备份时为 $expect 行"
                bad=1
            fi
        done < "$WORK_DIR/counts.txt"
        (( checked > 0 )) || warn "备份里没有任何表，跳过行数核对"
        (( bad == 0 )) || die 1 "恢复校验未通过：行数与备份不一致"
    else
        warn "归档没有 counts.txt，跳过行数核对"
    fi

    ok "恢复完成。浏览器可直接访问（报告目录是 bind mount，无需重启容器）"
    # 用 env_get 而不是 grep 管道：pipefail 下 grep 无匹配会让「恢复已成功」的脚本 exit 1
    local port
    port=$(env_get ACCESS_PORT)
    printf 'NEXT  : curl -fsS http://127.0.0.1:%s/report/ | head\n' "${port:-8080}"
}

# -------------------------------------------------------------------- 主流程 --
main() {
    parse_args "$@"

    case "$ACTION" in
        backup)  do_backup ;;
        restore) do_restore ;;
        list)    do_list ;;
        verify)  do_verify "$VERIFY_ARCHIVE" ;;
        *)       usage 2 ;;
    esac
}

main "$@"
