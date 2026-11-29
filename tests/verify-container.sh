#!/usr/bin/env bash
# =============================================================================
# tests/verify-container.sh —— 容器与镜像模块的「一键验收」
#
# 把 Issue 里的验收项变成可重复执行的检查，逐项打印结果并生成 Markdown 记录：
#   ① docker compose config 通过
#   ② compose ps 显示 healthy（web + db）
#   ③ curl 可访问（/healthz、/dashboard/、/report/）
#   ④ docker exec 查 Web 服务用户为非 root
#   ⑤ docker images 体积 < 100MB
#   ⑥ 挂载齐全（data/logs、out、conf、dashboard、db 卷）
#   ⑦ 容器日志 max-size / max-file 生效
#   ⑧ 容器重建后数据仍在（卷与 bind mount 都生效）
#   ⑨ backup.sh 入口可用（--help / --list）
#
# 用法：
#   ./tests/verify-container.sh                 # 全量验收
#   ./tests/verify-container.sh --skip-restart  # 跳过「重建容器」的重活
#   ./tests/verify-container.sh --report docs/验收记录.md
#
# 退出码：0 全部通过；1 有失败项；2 参数错误；3 环境未就绪
# =============================================================================
set -uo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$SCRIPT_DIR"

PROG=${0##*/}
REPORT_FILE="docs/验收记录-实测.md"
DO_RESTART=1
AUTO_UP=0

PASSED=0
FAILED=0
SKIPPED=0
declare -a MD_ROWS=()

if [[ -t 1 ]]; then
    C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YEL=$'\033[33m'; C_BLD=$'\033[1m'; C_OFF=$'\033[0m'
else
    C_RED=""; C_GRN=""; C_YEL=""; C_BLD=""; C_OFF=""
fi

usage() {
    cat <<'EOF'
用法: tests/verify-container.sh [选项]

  --report <文件>   验收记录输出路径（默认 docs/验收记录-实测.md）
  --skip-restart    跳过「down + up 后数据仍在」的重活
  --auto-up         未启动时自动 docker compose up -d
  -h, --help        显示本帮助
EOF
    exit "${1:-0}"
}

while (( $# )); do
    case "$1" in
        --report)     [[ $# -ge 2 ]] || usage 2; REPORT_FILE=$2; shift 2 ;;
        --skip-restart) DO_RESTART=0; shift ;;
        --auto-up)    AUTO_UP=1; shift ;;
        -h|--help)    usage 0 ;;
        *)            printf '%s: 未知选项 %s\n' "$PROG" "$1" >&2; usage 2 ;;
    esac
done

# ---------------------------------------------------------------- 输出与记录 --
section() { printf '\n%s[%s]%s\n' "$C_BLD" "$*" "$C_OFF"; }

md_row() {  # status | item | detail
    MD_ROWS+=("| $1 | $2 | $3 |")
}

pass() {
    PASSED=$(( PASSED + 1 ))
    printf '  %s✓%s %s\n' "$C_GRN" "$C_OFF" "$1"
    md_row "PASS" "$1" "${2:-}"
}

fail() {
    FAILED=$(( FAILED + 1 ))
    printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$1"
    [[ -n ${2:-} ]] && printf '      %s\n' "$2"
    md_row "**FAIL**" "$1" "${2:-}"
}

skip() {
    SKIPPED=$(( SKIPPED + 1 ))
    printf '  %s- 跳过%s %s\n' "$C_YEL" "$C_OFF" "$1"
    md_row "SKIP" "$1" "${2:-}"
}

# ------------------------------------------------------------------ 小工具 --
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

http_code() {
    if command -v curl >/dev/null 2>&1; then
        curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$1" 2>/dev/null || true
    else
        wget -q -S -O /dev/null -T 5 "$1" 2>&1 | awk '/HTTP\//{c=$2} END{print (c==""?0:c)}'
    fi
}

wait_healthy() {   # 容器名 超时秒
    local name=$1 timeout=${2:-180} waited=0 status
    while (( waited < timeout )); do
        status=$(docker inspect -f \
            '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
            "$name" 2>/dev/null || printf 'missing')
        case $status in
            healthy) return 0 ;;
            running|starting) ;;      # 没配 healthcheck 或还在宽限期
            unhealthy|exited|dead) return 1 ;;
            missing) ;;
        esac
        sleep 2
        waited=$(( waited + 2 ))
    done
    return 1
}

# ============================================================================
# 0. 前置：依赖与 .env
# ============================================================================
section "0/9 前置检查"

if ! command -v docker >/dev/null 2>&1; then
    printf '%s缺少 docker，验收无法进行（exit 3）%s\n' "$C_RED" "$C_OFF" >&2
    exit 3
fi
pass "docker 可用：$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown)"

if docker compose version >/dev/null 2>&1; then
    pass "docker compose 可用：$(docker compose version --short 2>/dev/null || echo v2)"
else
    fail "docker compose 不可用" "需要 Docker 24 + Compose v2"
    printf '%s无法继续（exit 3）%s\n' "$C_RED" "$C_OFF" >&2
    exit 3
fi

if [[ ! -f .env ]]; then
    fail ".env 不存在" "先执行 ./init.sh，或 cp .env.example .env 并替换 __CHANGE_ME__"
    printf '%s无法继续（exit 3）%s\n' "$C_RED" "$C_OFF" >&2
    exit 3
fi
if grep -Eq '__CHANGE_ME__|=replace-me' .env; then
    fail ".env 里还有占位口令（__CHANGE_ME__ 或 replace-me）" "执行 ./init.sh 生成随机口令后再验收"
else
    pass ".env 已填写（无占位值）"
fi

if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if git ls-files --error-unmatch .env >/dev/null 2>&1; then
        fail ".env 被 Git 跟踪（口令入库）" "执行 git rm --cached .env 并确认 .gitignore 生效"
    else
        pass ".env 未被 Git 跟踪（口令不入库）"
    fi
fi

PORT=$(env_get WEB_PORT); [[ -z $PORT ]] && PORT=$(env_get ACCESS_PORT); PORT=${PORT:-8080}
WEB_TAG=$(env_get WEB_IMAGE_TAG); WEB_TAG=${WEB_TAG:-1.0}
DB_NAME=$(env_get DB_NAME); DB_NAME=${DB_NAME:-logops}
DB_USER=$(env_get DB_USER); DB_USER=${DB_USER:-logops}
DB_PASSWORD=$(env_get DB_PASSWORD)
BASE="http://127.0.0.1:${PORT}"

# ============================================================================
# 1. compose config
# ============================================================================
section "1/9 docker compose config"

config_err=$(dc config -q 2>&1) && pass "docker compose config 通过（语法 + 变量替换）" \
    || fail "docker compose config 失败" "$config_err"

services=$(dc config --services 2>/dev/null | sort | tr '\n' ' ')
if [[ $services == *web* && $services == *db* ]]; then
    pass "服务定义完整：$services"
else
    fail "服务定义缺项：$services" "需要 web 与 db"
fi

# ============================================================================
# 2. 服务状态
# ============================================================================
section "2/9 服务状态（compose ps）"

running=$(dc ps --status running --services 2>/dev/null | tr '\n' ' ')
if [[ $running != *web* ]]; then
    if (( AUTO_UP )); then
        printf '  栈未启动，按 --auto-up 拉起 ...\n'
        dc up -d
        sleep 3
    else
        fail "web 未运行" "先 docker compose up -d（或加 --auto-up）"
    fi
fi

dc ps 2>/dev/null | sed 's/^/  /'

if wait_healthy logops-web 120; then
    pass "logops-web 健康状态：$(docker inspect -f '{{.State.Health.Status}}' logops-web 2>/dev/null || echo running)"
else
    fail "logops-web 未达到 healthy" "docker inspect --format '{{json .State.Health}}' logops-web 看最后一次探针输出"
fi

if wait_healthy logops-db 180; then
    pass "logops-db 健康状态：$(docker inspect -f '{{.State.Health.Status}}' logops-db 2>/dev/null || echo running)"
else
    fail "logops-db 未达到 healthy" "docker logs logops-db --tail 50"
fi

if [[ $(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' logops-web 2>/dev/null) == "unless-stopped" ]]; then
    pass "重启策略：unless-stopped（宿主重启可自愈）"
else
    fail "重启策略不是 unless-stopped"
fi

# ============================================================================
# 3. 镜像体积
# ============================================================================
section "3/9 镜像体积（docker images）"

image="logops-web:${WEB_TAG}"
size_bytes=$(docker image inspect "$image" --format '{{.Size}}' 2>/dev/null || printf '0')
if [[ $size_bytes =~ ^[0-9]+$ ]] && (( size_bytes > 0 )); then
    size_mb=$(awk -v b="$size_bytes" 'BEGIN{printf "%.1f", b/1024/1024}')
    if (( size_bytes < 100 * 1024 * 1024 )); then
        pass "Web 镜像 ${image} = ${size_mb} MB（< 100MB）"
    else
        fail "Web 镜像体积 ${size_mb} MB 超过 100MB"
    fi
    docker images | awk 'NR==1 || /logops/' | sed 's/^/  /'
else
    fail "找不到镜像 ${image}" "先 docker compose build"
fi

# ============================================================================
# 4. HTTP 可达
# ============================================================================
section "4/9 HTTP 可达（curl）"

for path in /healthz /dashboard/ /report/ /; do
    code=$(http_code "${BASE}${path}")
    if [[ $code == 200 || $code == 302 ]]; then
        pass "GET ${path} → ${code}"
    else
        fail "GET ${path} → ${code}" "检查端口映射与挂载：${BASE}${path}"
    fi
done

body=$(curl -fsS --max-time 5 "${BASE}/healthz" 2>/dev/null || true)
if [[ $body == *ok* ]]; then
    pass "/healthz 返回 ok"
else
    fail "/healthz 内容异常：${body:-<空>}"
fi

# ============================================================================
# 5. 非 root
# ============================================================================
section "5/9 非 root 运行"

uid=$(dc exec -T web id -u 2>/dev/null | tr -d '[:space:]')
who=$(dc exec -T web whoami 2>/dev/null | tr -d '[:space:]')
conf_user=$(docker inspect -f '{{.Config.User}}' logops-web 2>/dev/null || true)

if [[ -n $uid && $uid != "0" ]]; then
    pass "容器内 id -u = ${uid}（whoami=${who}）"
else
    fail "容器内仍是 root（id -u=${uid:-?}）" "Dockerfile 需要 USER nginx"
fi

if [[ -n $conf_user && $conf_user != "root" && $conf_user != "" ]]; then
    pass "镜像 Config.User = ${conf_user}"
else
    fail "镜像 Config.User 未设置为非 root"
fi

uid2=$(dc exec -T web sh -c 'id -u' 2>/dev/null | tr -d '[:space:]')
if [[ -z $uid2 ]]; then
    fail "docker exec 取不到 uid（容器未运行？）"
elif [[ $uid2 == "0" ]]; then
    fail "docker exec 查到 uid=0（与验收标准不符）"
else
    pass "docker exec 直接查询结果与验收标准一致（uid=${uid2}）"
fi

# ============================================================================
# 6. 挂载与卷
# ============================================================================
section "6/9 挂载与持久化卷"

# 注意：inspect 的 .Mounts[] 是 types.MountPoint，字段是 RW（不是 ReadOnly）；
# 取不存在的字段会让模板执行失败并整体返回空，所以这里用 RW 反推只读。
mounts=$(docker inspect -f \
    '{{range .Mounts}}{{.Destination}}|{{.Type}}|{{if .RW}}false{{else}}true{{end}}{{println}}{{end}}' \
    logops-web 2>/dev/null || true)
if [[ -z $mounts ]]; then
    fail "取不到挂载信息" "docker inspect logops-web --format '{{json .Mounts}}'"
fi

for dest in /var/log/nginx /usr/share/nginx/html/report /etc/nginx/nginx.conf /etc/nginx/conf.d /usr/share/nginx/html/dashboard; do
    if grep -q "^${dest}|" <<< "$mounts"; then
        pass "挂载存在：${dest}"
    else
        fail "缺少挂载：${dest}" "docker inspect logops-web --format '{{json .Mounts}}'"
    fi
done

if grep -q '^/var/log/nginx|bind|true' <<< "$mounts"; then
    pass "data/logs 以只读方式挂载（容器改不动宿主日志）"
else
    fail "data/logs 挂载不是只读"
fi

if docker volume inspect logops_db_data >/dev/null 2>&1; then
    pass "命名卷存在：logops_db_data → $(docker volume inspect -f '{{.Mountpoint}}' logops_db_data)"
else
    fail "命名卷 logops_db_data 不存在"
fi

if grep -q '^/var/lib/mysql|volume' <<< "$(docker inspect -f '{{range .Mounts}}{{.Destination}}|{{.Type}}{{println}}{{end}}' logops-db 2>/dev/null || true)"; then
    pass "db 数据目录挂到命名卷（容器删了数据仍在）"
else
    fail "db 的 /var/lib/mysql 没有挂到卷"
fi

# ============================================================================
# 7. 容器日志轮转配置
# ============================================================================
section "7/9 容器日志轮转（max-size / max-file）"

logcfg=$(docker inspect -f '{{json .HostConfig.LogConfig}}' logops-web 2>/dev/null || true)
if [[ $logcfg == *'"max-size"'* && $logcfg == *'"max-file"'* ]]; then
    pass "web 日志驱动配置：${logcfg}"
else
    fail "web 未配置 max-size/max-file：${logcfg:-<空>}"
fi

dblogcfg=$(docker inspect -f '{{json .HostConfig.LogConfig}}' logops-db 2>/dev/null || true)
if [[ $dblogcfg == *'"max-size"'* ]]; then
    pass "db 日志驱动配置：${dblogcfg}"
else
    fail "db 未配置 max-size：${dblogcfg:-<空>}"
fi

jsonlog=$(docker inspect -f '{{.LogPath}}' logops-web 2>/dev/null || true)
if [[ -z $jsonlog ]]; then
    fail "取不到容器日志路径" "docker inspect -f '{{.LogPath}}' logops-web 失败"
elif [[ -f $jsonlog ]]; then
    pass "容器日志实际落盘：$(basename "$(dirname "$jsonlog")")/$(basename "$jsonlog")（$(du -h "$jsonlog" | cut -f1)）"
else
    pass "容器日志路径：${jsonlog}（宿主无权读取 /var/lib/docker，属正常）"
fi

# ============================================================================
# 8. 重建容器后数据仍在
# ============================================================================
section "8/9 数据持久化（down → up 后仍在）"

if (( ! DO_RESTART )); then
    skip "重建容器验证（--skip-restart）"
else
    stamp=$(date +%Y%m%d%H%M%S)
    probe_rel="verify/probe-${stamp}.txt"
    mkdir -p out/verify data/logs/verify
    printf 'persist probe %s\n' "$(date -Iseconds)" > "out/${probe_rel}"
    printf 'log probe %s\n' "$(date -Iseconds)" > "data/logs/verify/probe-${stamp}.log"

    code=$(http_code "${BASE}/report/${probe_rel}")
    if [[ $code == 200 ]]; then
        pass "重建前：报告探针可访问（HTTP ${code}）"
    else
        fail "重建前：报告探针不可访问（HTTP ${code}）" "out/ 挂载到 /report/ 是否生效"
    fi

    # 数据库探针：写入一行，重建后必须还在
    dc exec -T -e MYSQL_PWD="$DB_PASSWORD" db \
        mariadb -h 127.0.0.1 --protocol=TCP -u"$DB_USER" "$DB_NAME" -e "
            CREATE TABLE IF NOT EXISTS verify_probe (
                id INT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
                note VARCHAR(64) NOT NULL,
                created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
            );
            INSERT INTO verify_probe(note) VALUES ('persist-${stamp}');" >/dev/null 2>&1 \
        && pass "重建前：数据库写入探针行成功" \
        || fail "重建前：数据库写入失败" "docker compose ps / docker logs logops-db"

    printf '  执行 docker compose down（不带 -v，卷必须保留）→ up -d ...\n'
    dc down >/dev/null 2>&1 || true
    if dc up -d >/dev/null 2>&1; then
        :
    else
        fail "docker compose up -d 失败"
    fi

    if wait_healthy logops-web 180; then
        pass "重建后：logops-web 重新 healthy"
    else
        fail "重建后：logops-web 未 healthy"
    fi
    wait_healthy logops-db 240 >/dev/null 2>&1 || true

    code=$(http_code "${BASE}/report/${probe_rel}")
    if [[ $code == 200 ]]; then
        pass "重建后：报告探针仍在（HTTP ${code}，bind mount 生效）"
    else
        fail "重建后：报告探针丢失（HTTP ${code}）"
    fi

    if [[ -f "data/logs/verify/probe-${stamp}.log" ]]; then
        pass "重建后：原始日志文件仍在（data/logs 卷生效）"
    else
        fail "重建后：日志文件丢失"
    fi

    rows=$(dc exec -T -e MYSQL_PWD="$DB_PASSWORD" db \
        mariadb -h 127.0.0.1 --protocol=TCP -u"$DB_USER" -N -B "$DB_NAME" \
        -e "SELECT COUNT(*) FROM verify_probe WHERE note='persist-${stamp}'" 2>/dev/null | tr -d '[:space:]')
    if [[ $rows == "1" ]]; then
        pass "重建后：数据库探针行仍在（命名卷生效）"
    else
        fail "重建后：数据库探针行丢失（rows=${rows:-?}）" "docker compose down -v 是否被误用？"
    fi

    # 清场：探针数据不留在交付物里（结果已记录在报告中）
    dc exec -T -e MYSQL_PWD="$DB_PASSWORD" db \
        mariadb -h 127.0.0.1 --protocol=TCP -u"$DB_USER" "$DB_NAME" \
        -e "DELETE FROM verify_probe WHERE note='persist-${stamp}'" >/dev/null 2>&1 || true
    rm -f "out/${probe_rel}" "data/logs/verify/probe-${stamp}.log"
fi

# ============================================================================
# 9. 备份入口冒烟
# ============================================================================
section "9/9 backup.sh 入口"

if [[ -x ./backup.sh ]]; then
    if ./backup.sh --help >/dev/null 2>&1; then
        pass "backup.sh --help 正常（exit 0）"
    else
        fail "backup.sh --help 返回非 0"
    fi
    if ./backup.sh --bogus-flag >/dev/null 2>&1; then
        fail "backup.sh 未拒绝非法参数" "应该 exit 2"
    else
        rc=$?
        if [[ $rc == 2 ]]; then pass "backup.sh 非法参数 → exit 2"; else fail "backup.sh 非法参数退出码 ${rc}（期望 2）"; fi
    fi
    ./backup.sh --list >/dev/null 2>&1 && pass "backup.sh --list 可用" || fail "backup.sh --list 失败"
else
    fail "根目录缺少可执行的 backup.sh" "chmod +x backup.sh"
fi

# ============================================================================
# 汇总 + 写记录
# ============================================================================
total=$(( PASSED + FAILED + SKIPPED ))
printf '\n%s================= 验收汇总 =================%s\n' "$C_BLD" "$C_OFF"
printf '  通过 %s%d%s   失败 %s%d%s   跳过 %s%d%s   合计 %d\n' \
    "$C_GRN" "$PASSED" "$C_OFF" "$C_RED" "$FAILED" "$C_OFF" "$C_YEL" "$SKIPPED" "$C_OFF" "$total"

mkdir -p "$(dirname "$REPORT_FILE")"
{
    printf '# 容器与镜像模块 · 验收记录（自动生成）\n\n'
    printf -- '- 生成时间：%s\n' "$(date '+%F %T %z')"
    printf -- '- 主机：%s\n' "$(uname -srm)"
    printf -- '- Docker：%s / Compose：%s\n' \
        "$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown)" \
        "$(docker compose version --short 2>/dev/null || echo unknown)"
    printf -- '- Web 访问地址：%s\n' "$BASE"
    printf -- '- 结果：**通过 %d 项 / 失败 %d 项 / 跳过 %d 项**\n\n' "$PASSED" "$FAILED" "$SKIPPED"
    printf '| 结果 | 检查项 | 说明 |\n| --- | --- | --- |\n'
    printf '%s\n' "${MD_ROWS[@]}"
    printf '\n## 附：docker compose ps\n\n```\n'
    dc ps 2>/dev/null || true
    printf '```\n\n## 附：docker images\n\n```\n'
    docker images 2>/dev/null | awk 'NR==1 || /logops/' || true
    printf '```\n'
} > "$REPORT_FILE"

printf '  记录已写入：%s\n' "$REPORT_FILE"

if (( FAILED > 0 )); then
    printf '\n%s有 %d 项未通过，请按上面的提示修复后重跑。%s\n' "$C_RED" "$FAILED" "$C_OFF"
    exit 1
fi
printf '\n%s全部检查通过，可以截图提交。%s\n' "$C_GRN" "$C_OFF"
exit 0
