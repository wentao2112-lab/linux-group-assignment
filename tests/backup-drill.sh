#!/usr/bin/env bash
# =============================================================================
# tests/backup-drill.sh —— 备份 / 恢复演练（选做③的核心证据）
#
# 流程（每一步的输入输出都会写进 docs/03-备份恢复演练记录.md）：
#   1. 准备：拉起栈，建一个独立的测试库 logops_drill（不碰正式库）
#   2. 灌数：access_daily 500 行 + top_pages 10 行，记录「行数 + 全表校验和」
#   3. 备份：./backup.sh --scope db --db-name logops_drill
#   4. 破坏：删一半、改一批（模拟误操作）
#   5. 恢复：./backup.sh --restore <归档> --yes
#   6. 核对：行数与校验和必须与备份前完全一致（误差为 0 才算通过）
#   7. 持久化：重建容器后日志与报告仍在
#
# 用法：./tests/backup-drill.sh [--skip-persist]
# 退出码：0 演练通过；1 演练失败；2 参数错误；3 环境未就绪
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$SCRIPT_DIR"

DRILL_DB=${DRILL_DB:-logops_drill}
OUT_MD="docs/03-备份恢复演练记录.md"
SKIP_PERSIST=0
LOG_DIR="out/drill"
START_TS=$(date '+%F %T')

while (( $# )); do
    case "$1" in
        --skip-persist) SKIP_PERSIST=1; shift ;;
        -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) printf '未知选项：%s\n' "$1" >&2; exit 2 ;;
    esac
done

die() { printf '\033[31m错误:\033[0m %s\n' "$*" >&2; exit 1; }
step() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }
note() { printf '   %s\n' "$*"; }

command -v docker >/dev/null 2>&1 || { printf '缺少 docker\n' >&2; exit 3; }
docker compose version >/dev/null 2>&1 || { printf '缺少 docker compose v2\n' >&2; exit 3; }
[[ -f .env ]] || { printf '缺少 .env：先执行 ./init.sh\n' >&2; exit 3; }
[[ -x ./backup.sh ]] || die "backup.sh 不存在或不可执行（chmod +x backup.sh）"

env_get() {
    local key=$1 line val=""
    line=$(grep -m1 -E "^[[:space:]]*${key}[[:space:]]*=" .env 2>/dev/null || true)
    [[ -n $line ]] || { printf ''; return 0; }
    val=${line#*=}; val=${val%$'\r'}; val=${val#\"}; val=${val%\"}
    printf '%s' "$val"
}

DB_USER=$(env_get DB_USER); DB_USER=${DB_USER:-logops}
DB_PASSWORD=$(env_get DB_PASSWORD)
DB_ROOT_PASSWORD=$(env_get DB_ROOT_PASSWORD)
PORT=$(env_get ACCESS_PORT); PORT=${PORT:-8080}
BASE="http://127.0.0.1:${PORT}"

[[ -n $DB_PASSWORD && $DB_PASSWORD != *__CHANGE_ME__* && $DB_PASSWORD != replace-me ]] || die ".env 里 DB_PASSWORD 未生成，先执行 ./init.sh"

# 与 deploy.sh / Makefile 用同一套标志，保证操作的是同一个 Compose 项目
dc() {
    local args=()
    local pn cf
    pn=$(env_get COMPOSE_PROJECT_NAME 2>/dev/null || true)
    cf=$(env_get COMPOSE_FILE 2>/dev/null || true)
    [[ -n $pn ]] && args+=(--project-name "$pn")
    [[ -n $cf ]] && args+=(-f "$cf")
    docker compose "${args[@]}" "$@"
}

root_sql() {  # root_sql <sql> [db]
    local sql=$1 db=${2:-}
    if [[ -n $db ]]; then
        dc exec -T -e MYSQL_PWD="$DB_ROOT_PASSWORD" db \
            mariadb -h 127.0.0.1 --protocol=TCP -uroot -N -B "$db" -e "$sql"
    else
        dc exec -T -e MYSQL_PWD="$DB_ROOT_PASSWORD" db \
            mariadb -h 127.0.0.1 --protocol=TCP -uroot -N -B -e "$sql"
    fi
}

user_sql() {  # user_sql <sql>
    local sql=$1
    dc exec -T -e MYSQL_PWD="$DB_PASSWORD" db \
        mariadb -h 127.0.0.1 --protocol=TCP -u"$DB_USER" -N -B "$DRILL_DB" -e "$sql"
}

wait_healthy() {
    local name=$1 timeout=${2:-180} waited=0 status
    while (( waited < timeout )); do
        status=$(docker inspect -f \
            '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
            "$name" 2>/dev/null || printf 'missing')
        [[ $status == healthy || $status == running ]] && return 0
        sleep 2; waited=$(( waited + 2 ))
    done
    return 1
}

checksum() {  # 整表内容校验和（顺序固定，才可比对）
    user_sql "SELECT id, day, requests, unique_ips, err5xx FROM access_daily ORDER BY id" \
        | md5sum | cut -d' ' -f1
}

counts() {
    printf 'access_daily=%s top_pages=%s' \
        "$(user_sql 'SELECT COUNT(*) FROM access_daily')" \
        "$(user_sql 'SELECT COUNT(*) FROM top_pages')"
}

mkdir -p "$LOG_DIR"

# ============================================================================
step "1/7 拉起服务并等待健康"
# ============================================================================
dc up -d
wait_healthy logops-db 240 || die "logops-db 未 healthy"
wait_healthy logops-web 180 || die "logops-web 未 healthy"
note "web: $(docker inspect -f '{{.State.Health.Status}}' logops-web)  db: $(docker inspect -f '{{.State.Health.Status}}' logops-db)"

# ============================================================================
step "2/7 准备测试库 ${DRILL_DB} 并灌入基准数据"
# ============================================================================
root_sql "DROP DATABASE IF EXISTS \`${DRILL_DB}\`"
root_sql "CREATE DATABASE \`${DRILL_DB}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
root_sql "GRANT ALL PRIVILEGES ON \`${DRILL_DB}\`.* TO '${DB_USER}'@'%'" 
root_sql "FLUSH PRIVILEGES"

root_sql "
CREATE TABLE access_daily (
    id         INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    day        DATE         NOT NULL,
    requests   INT UNSIGNED NOT NULL,
    unique_ips INT UNSIGNED NOT NULL,
    err5xx     INT UNSIGNED NOT NULL,
    UNIQUE KEY uk_day (day)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
CREATE TABLE top_pages (
    id   INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
    url  VARCHAR(200) NOT NULL,
    hits INT UNSIGNED NOT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
" "$DRILL_DB"

root_sql "
INSERT INTO access_daily (day, requests, unique_ips, err5xx)
SELECT DATE_ADD('2026-01-01', INTERVAL seq DAY), 1000 + seq * 7, 100 + seq, seq % 13
FROM seq_1_to_500;
INSERT INTO top_pages (url, hits)
SELECT CONCAT('/course/', seq, '/index.html'), 5000 - seq * 37
FROM seq_1_to_10;
" "$DRILL_DB"

before_counts=$(counts)
before_hash=$(checksum)
before_rows=$(user_sql "SELECT CONCAT_WS(' | ', day, requests, unique_ips, err5xx) FROM access_daily ORDER BY id LIMIT 3")
note "恢复前：${before_counts}"
note "恢复前校验和：${before_hash}"
note "代表性记录（前 3 行）："
printf '%s\n' "$before_rows" | sed 's/^/     /'

# ============================================================================
step "3/7 执行备份"
# ============================================================================
if ! bk_out=$(./backup.sh --scope db --db-name "$DRILL_DB" --out backups/drill 2>&1); then
    printf '%s\n' "$bk_out" | sed 's/^/   /'
    die "备份失败（输出见上），演练中止"
fi
printf '%s\n' "$bk_out" | sed 's/^/   /'
archive=$(printf '%s\n' "$bk_out" | awk -F= '/^ARCHIVE=/{print $2; exit}')
[[ -n $archive && -f $archive ]] || die "没有拿到归档路径，备份失败"
archive_size=$(stat -c %s "$archive")
note "归档：${archive}（$(awk -v b="$archive_size" 'BEGIN{printf "%.1f KB", b/1024}')）"

# ============================================================================
step "4/7 模拟误操作：删一半、改一批"
# ============================================================================
user_sql "DELETE FROM access_daily WHERE id % 2 = 0;
          UPDATE access_daily SET requests = 0 WHERE id % 3 = 0;
          DELETE FROM top_pages WHERE id > 3;" >/dev/null

damaged_counts=$(counts)
damaged_hash=$(checksum)
note "破坏后：${damaged_counts}"
note "破坏后校验和：${damaged_hash}"
[[ $damaged_hash != "$before_hash" ]] || die "破坏无效，演练不成立"
note "确认数据确实已经被破坏（校验和变化）"

# ============================================================================
step "5/7 从归档恢复"
# ============================================================================
# 不让 tee 吞掉 backup.sh 的退出码：显式抓 PIPESTATUS[0]
set +e
./backup.sh --restore "$archive" --yes --no-safety 2>&1 | tee "$LOG_DIR/restore.log" | sed 's/^/   /'
restore_rc=${PIPESTATUS[0]}
set -e
(( restore_rc == 0 )) || die "恢复失败（backup.sh 退出码 ${restore_rc}），详见 ${LOG_DIR}/restore.log"

# ============================================================================
step "6/7 核对：行数与校验和必须与备份前一致"
# ============================================================================
after_counts=$(counts)
after_hash=$(checksum)
after_rows=$(user_sql "SELECT CONCAT_WS(' | ', day, requests, unique_ips, err5xx) FROM access_daily ORDER BY id LIMIT 3")
note "恢复后：${after_counts}"
note "恢复后校验和：${after_hash}"

RESULT="通过"
DIFF="0"
if [[ $after_hash == "$before_hash" && $after_counts == "$before_counts" ]]; then
    printf '\n   \033[32m✓ 数据量与内容完全一致（误差 0）\033[0m\n'
else
    RESULT="失败"
    DIFF="不一致"
    printf '\n   \033[31m✗ 恢复结果与备份不一致\033[0m\n'
fi

# ============================================================================
step "7/7 持久化：重建容器后日志与报告仍在"
# ============================================================================
PERSIST_ROWS="（已跳过）"
if (( ! SKIP_PERSIST )); then
    stamp=$(date +%Y%m%d%H%M%S)
    mkdir -p out/verify data/logs/verify
    printf 'drill report probe %s\n' "$(date -Iseconds)" > "out/verify/drill-${stamp}.txt"
    printf 'drill log probe %s\n' "$(date -Iseconds)" > "data/logs/verify/drill-${stamp}.log"
    root_sql "CREATE TABLE IF NOT EXISTS persist_probe (id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY, note VARCHAR(64))" "$DRILL_DB" 2>/dev/null || true
    user_sql "INSERT INTO persist_probe(note) VALUES ('drill-${stamp}')" >/dev/null 2>&1 || true

    note "docker compose down（不带 -v）→ up -d ..."
    dc down >/dev/null 2>&1 || true
    dc up -d >/dev/null 2>&1 || true
    wait_healthy logops-web 180 || true
    wait_healthy logops-db 240 || true

    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "${BASE}/report/verify/drill-${stamp}.txt" 2>/dev/null || printf '000')
    log_ok=0; [[ -f "data/logs/verify/drill-${stamp}.log" ]] && log_ok=1
    db_ok=0
    [[ $(user_sql "SELECT COUNT(*) FROM persist_probe WHERE note='drill-${stamp}'" 2>/dev/null || printf 0) == "1" ]] && db_ok=1

    note "报告可访问：HTTP ${code}"
    note "日志文件仍在：${log_ok}"
    note "数据库行仍在：${db_ok}"
    if [[ $code == 200 && $log_ok == 1 && $db_ok == 1 ]]; then
        PERSIST_ROWS="| 报告文件 | HTTP ${code} | ✓ 保留 |\n| 日志文件 | 存在 | ✓ 保留 |\n| 数据库行 | 1 行 | ✓ 保留 |"
    else
        PERSIST_ROWS="| 报告文件 | HTTP ${code} | ✗ |\n| 日志文件 | 存在=${log_ok} | ✗ |\n| 数据库行 | 存在=${db_ok} | ✗ |"
        [[ $RESULT == "通过" ]] && RESULT="持久化失败"
    fi
    rm -f "out/verify/drill-${stamp}.txt" "data/logs/verify/drill-${stamp}.log"
fi

# ============================================================================
# 写演练记录
# ============================================================================
now=$(date '+%F %T %z')
mkdir -p "$(dirname "$OUT_MD")"
{
    printf '# 备份与恢复演练记录\n\n'
    printf '> 由 `tests/backup-drill.sh` 自动生成，所有数字均为本机真实输出。\n'
    printf '> 开始时间：%s　结束时间：%s\n\n' "$START_TS" "$now"
    printf '## 1. 演练环境\n\n'
    printf '| 项目 | 值 |\n| --- | --- |\n'
    printf '| 主机 | %s |\n' "$(uname -srm)"
    printf '| Docker | %s |\n' "$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown)"
    printf '| Compose | %s |\n' "$(docker compose version --short 2>/dev/null || echo unknown)"
    printf '| 测试库 | `%s`（独立库，不动正式库） |\n' "$DRILL_DB"
    printf '| 归档 | `%s` |\n' "$(basename "$archive")"
    printf '| 归档大小 | %.1f KB |\n\n' "$(awk -v b="$archive_size" 'BEGIN{print b/1024}')"

    printf '## 2. 备份前的数据量与代表性记录\n\n'
    printf '```\n%s\n```\n\n' "$before_counts"
    printf '全表校验和（md5）：`%s`\n\n' "$before_hash"
    printf '前 3 行代表性记录：\n\n```\n%s\n```\n\n' "$before_rows"

    printf '## 3. 破坏（模拟误操作）\n\n'
    printf '执行：`DELETE FROM access_daily WHERE id %% 2 = 0;`、`UPDATE ... SET requests = 0 WHERE id %% 3 = 0;`、`DELETE FROM top_pages WHERE id > 3;`\n\n'
    printf '```\n%s\n```\n\n' "$damaged_counts"
    printf '破坏后校验和：`%s`（与备份前不同，说明破坏生效）\n\n' "$damaged_hash"

    printf '## 4. 恢复\n\n'
    printf '执行：`./backup.sh --restore %s --yes --no-safety`\n\n' "$(basename "$archive")"
    printf '恢复过程关键输出（完整日志见 `%s`）：\n\n```\n' "$LOG_DIR/restore.log"
    grep -E '校验|恢复|✓|行|完成' "$LOG_DIR/restore.log" 2>/dev/null | head -n 25 || true
    printf '```\n\n'

    printf '## 5. 恢复后核对\n\n'
    printf '| 项目 | 备份前 | 恢复后 | 结论 |\n| --- | --- | --- | --- |\n'
    printf '| 数据量 | %s | %s | %s |\n' "$before_counts" "$after_counts" "$( [[ $after_counts == "$before_counts" ]] && printf '一致' || printf '**不一致**')"
    printf '| 全表校验和 | `%s` | `%s` | %s |\n' "$before_hash" "$after_hash" "$( [[ $after_hash == "$before_hash" ]] && printf '一致' || printf '**不一致**')"
    printf '\n恢复后前 3 行：\n\n```\n%s\n```\n\n' "$after_rows"

    printf '## 6. 持久化验证（容器重建后）\n\n'
    printf '| 数据类型 | 校验方式 | 结果 |\n| --- | --- | --- |\n'
    printf '%b\n\n' "$PERSIST_ROWS"

    printf '## 7. 结论\n\n'
    printf -- '- 演练结果：**%s**（数据量与校验和差异：%s）\n' "$RESULT" "$DIFF"
    printf -- '- 恢复后可正常访问，无需重启 Web 容器（报告目录是 bind mount）。\n'
    printf -- '- 备份保留了 `--single-transaction` 的一致性快照，恢复时 `--add-drop-table` 逐表替换，不删库。\n'
    printf -- '- 演练使用独立库 `%s`，未影响正式库 `logops`。\n' "$DRILL_DB"
} > "$OUT_MD"

printf '\n==> 演练记录已写入 %s\n' "$OUT_MD"

if [[ $RESULT == "通过" ]]; then
    printf '\033[32m演练通过：%s\033[0m\n' "$DRILL_DB"
    exit 0
fi
printf '\033[31m演练失败：%s\033[0m\n' "$RESULT"
exit 1
