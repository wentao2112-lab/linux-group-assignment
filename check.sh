#!/usr/bin/env bash
# M5：项目巡检。异常写入项目根目录的 alert.log，并以 1 退出。
set -euo pipefail
export LC_ALL=C
usage() { printf '用法: ./check.sh [-h|--help]\n检查磁盘、内存、Compose 服务及 Web 端口。\n'; }
if (( $# )); then
    if (( $# == 1 )) && [[ $1 == -h || $1 == --help ]]; then
        usage
        exit 0
    fi
    usage >&2
    exit 2
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
failed=0
alert() {
    local msg
    failed=1
    msg="[$(date '+%F %T')] ALERT: $*"
    printf '%s\n' "$msg" >&2
    printf '%s\n' "$msg" >> alert.log || { echo '无法写入 alert.log' >&2; exit 1; }
}

# 只读取所需字段，保留服务列表中的空格。外部环境优先，不执行 .env。
if [[ ! -f .env || ! -r .env ]]; then
    alert '无法读取 .env，请先执行 ./init.sh'
    exit 1
fi
while IFS= read -r line || [[ -n "$line" ]]; do
    [[ $line =~ ^[[:space:]]*(COMPOSE_PROJECT_NAME|COMPOSE_FILE|DEPLOY_SERVICES|ACCESS_HOST|ACCESS_PORT)=(.*)$ ]] || continue
    key=${BASH_REMATCH[1]}
    value=${BASH_REMATCH[2]}
    if [[ $value == \"*\" || $value == \'*\' ]]; then
        value=${value:1:-1}
    fi
    if [[ ! -v $key ]]; then
        printf -v "$key" '%s' "$value"
    fi
done < .env
for key in COMPOSE_PROJECT_NAME COMPOSE_FILE DEPLOY_SERVICES ACCESS_PORT; do
    [[ ${!key:-} =~ [^[:space:]] ]] || alert "缺少配置 $key"
done
(( failed == 0 )) || exit 1

if disk=$(df -P / | awk 'NR==2 {sub(/%$/, "", $5); print $5}') && [[ $disk =~ ^[0-9]+$ ]]; then
    (( disk <= 80 )) || alert "根磁盘使用率 ${disk}% 超过 80%"
else
    alert '无法读取根磁盘使用率'
fi
# 先比较实际比例，再格式化显示，避免 90.5% 被截断为 90%。
if mem=$(free -k | awk '$1=="Mem:" && $2>0 && $3~/^[0-9]+$/ {if ($3*100 > $2*90) printf "%.2f%%", $3*100/$2; else print "ok"}') && [[ -n $mem ]]; then
    [[ $mem == ok ]] || alert "内存使用率 $mem 超过 90%"
else
    alert '无法读取内存使用率'
fi

if ! docker info >/dev/null 2>&1; then
    alert 'Docker 不可用，请检查服务与访问权限'
else
    compose=(docker compose --project-name "$COMPOSE_PROJECT_NAME" --project-directory "$PWD" -f "$COMPOSE_FILE")
    read -r -a services <<< "$DEPLOY_SERVICES"
    for service in "${services[@]}"; do
        if [[ ! $service =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
            alert "服务名无效: $service"
        elif ! ids=$("${compose[@]}" ps -aq "$service"); then
            alert "无法查询 Compose 服务 $service"
        elif [[ -z $ids ]]; then
            alert "$service 容器不存在"
        else
            while IFS= read -r id; do
                if ! state=$(docker inspect --format '{{.State.Status}}' "$id"); then
                    alert "无法读取 $service 容器 $id 的状态"
                elif [[ $state != running ]]; then
                    alert "$service 容器 $id 未运行 ($state)"
                fi
            done <<< "$ids"
        fi
    done
fi

host=${ACCESS_HOST:-127.0.0.1}
[[ $host != 0.0.0.0 ]] || host=127.0.0.1
if [[ ! $ACCESS_PORT =~ ^[0-9]{1,5}$ ]] || (( 10#$ACCESS_PORT < 1 || 10#$ACCESS_PORT > 65535 )); then
    alert 'ACCESS_PORT 无效'
elif ! timeout 3 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$ACCESS_PORT" 2>/dev/null; then
    alert "Web 端口 $host:$ACCESS_PORT 无法连接"
fi
exit "$failed"
