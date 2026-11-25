#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"

usage() {
    cat <<'EOF'
用法: ./deploy.sh [--help]

按 Compose 配置执行 build → up --no-recreate → 等待指定服务 healthy →
调用 analyze.sh --log --top --out，并在失败时只清理本次新增容器。
正式报告为 report.md 和 summary.csv。
EOF
}

fail() {
    local message=$1
    local code=${2:-1}
    printf '错误: %s\n' "$message" >&2
    exit "$code"
}

while (($# > 0)); do
    case "$1" in
        --help|-h)
            usage
            exit 0
            ;;
        *)
            usage >&2
            fail "不支持的参数: $1" 2
            ;;
    esac
done

[[ -f "$ENV_FILE" ]] || fail "找不到 .env，请先运行 $SCRIPT_DIR/init.sh" 1

# 只接受 KEY=VALUE 配置，不执行 .env 中的命令替换、函数或其他 Bash 代码。
load_env() {
    local line trimmed key value
    while IFS= read -r line || [[ -n "$line" ]]; do
        trimmed="${line#"${line%%[![:space:]]*}"}"
        [[ -z "$trimmed" || "${trimmed:0:1}" == '#' ]] && continue
        if [[ ! "$trimmed" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            fail ".env 包含不支持的配置行: $line" 2
        fi
        key=${BASH_REMATCH[1]}
        value=${BASH_REMATCH[2]}
        if [[ "$value" == \"* ]]; then
            [[ "$value" == *\" ]] || fail ".env 中的双引号值未闭合: $key" 2
            value=${value:1:${#value}-2}
        elif [[ "$value" == \'* ]]; then
            [[ "$value" == *\' ]] || fail ".env 中的单引号值未闭合: $key" 2
            value=${value:1:${#value}-2}
        fi
        # Shell-provided values have priority over .env defaults. The file is
        # still parsed as data and is never sourced or evaluated.
        if [[ -v "$key" ]]; then
            continue
        fi
        printf -v "$key" '%s' "$value"
        # shellcheck disable=SC2163
        export "$key"
    done < "$ENV_FILE"
}

load_env

require_value() {
    local name=$1
    [[ -n ${!name:-} ]] || fail "缺少必需配置: $name" 2
}

if ! command -v docker >/dev/null 2>&1; then
    fail '缺少依赖: Docker' 1
fi
compose_version=''
if ! compose_version=$(docker compose version --short 2>/dev/null); then
    fail '缺少依赖: Docker Compose v2（需要 docker compose）' 1
fi
if [[ ! "$compose_version" =~ ^v?([0-9]+)\. ]]; then
    fail "无法识别 Docker Compose 主版本: $compose_version" 1
fi
compose_major=${BASH_REMATCH[1]}
if ((compose_major < 2)); then
    fail "Docker Compose 主版本必须为 2 或更高，当前为: $compose_version" 1
fi

resolve_path() {
    local value=$1
    if [[ "$value" = /* ]]; then
        printf '%s\n' "$value"
    else
        printf '%s/%s\n' "$SCRIPT_DIR" "$value"
    fi
}

require_value COMPOSE_PROJECT_NAME
require_value COMPOSE_FILE
require_value DEPLOY_SERVICES
require_value ANALYZE_SCRIPT
require_value LOG_PATH
require_value TOP_N
require_value REPORT_DIR
require_value ACCESS_PORT

resolved_compose_file=$(resolve_path "$COMPOSE_FILE")
resolved_analyze_script=$(resolve_path "$ANALYZE_SCRIPT")
resolved_log_path=$(resolve_path "$LOG_PATH")
resolved_report_dir=$(resolve_path "$REPORT_DIR")
health_timeout=${HEALTH_TIMEOUT_SECONDS:-60}
health_interval=${HEALTH_INTERVAL_SECONDS:-2}
access_host=${ACCESS_HOST:-127.0.0.1}
access_scheme=${ACCESS_SCHEME:-http}
health_services_value=${HEALTH_SERVICES:-$DEPLOY_SERVICES}

[[ -f "$resolved_compose_file" ]] || fail "找不到 Compose 文件: $resolved_compose_file" 1
[[ -f "$resolved_analyze_script" ]] || fail "找不到分析脚本: $resolved_analyze_script" 1
[[ "$health_timeout" =~ ^[1-9][0-9]*$ ]] || fail 'HEALTH_TIMEOUT_SECONDS 必须是正整数' 2
[[ "$health_interval" =~ ^[1-9][0-9]*$ ]] || fail 'HEALTH_INTERVAL_SECONDS 必须是正整数' 2
[[ "$TOP_N" =~ ^[1-9][0-9]*$ ]] || fail 'TOP_N 必须是正整数' 2
[[ "$ACCESS_PORT" =~ ^[0-9]+$ ]] || fail 'ACCESS_PORT 必须是数字' 2

IFS=' ' read -r -a deploy_services <<< "$DEPLOY_SERVICES"
IFS=' ' read -r -a health_services <<< "$health_services_value"
(( ${#deploy_services[@]} > 0 )) || fail 'DEPLOY_SERVICES 不能为空' 2
(( ${#health_services[@]} > 0 )) || fail 'HEALTH_SERVICES 不能为空' 2
for service in "${deploy_services[@]}" "${health_services[@]}"; do
    [[ "$service" =~ ^[A-Za-z0-9_.-]+$ ]] || fail "服务名包含不支持的字符: $service" 2
done

cd -- "$SCRIPT_DIR"
compose=(docker compose --project-name "$COMPOSE_PROJECT_NAME" --project-directory "$SCRIPT_DIR" -f "$resolved_compose_file")

declare -A before_containers=()
declare -A before_running=()
declare -A new_containers=()
declare -A started_existing=()
state_discovery_failed=0

snapshot_before() {
    local ids id full_id running
    # Query the complete Compose project, not only requested services. This
    # includes containers started automatically through depends_on.
    ids=$("${compose[@]}" ps -aq) || {
        printf '部署失败：无法读取部署前 Compose 项目容器列表。\n' >&2
        return 1
    }
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        full_id=$(docker inspect --format '{{.Id}}' "$id") || {
            printf '部署失败：无法读取部署前容器 ID (%s)。\n' "$id" >&2
            return 1
        }
        running=$(docker inspect --format '{{.State.Running}}' "$id") || {
            printf '部署失败：无法读取部署前容器状态 (%s)。\n' "$id" >&2
            return 1
        }
        before_containers["$full_id"]=$id
        before_running["$full_id"]=$running
    done <<< "$ids"
}

collect_after() {
    local ids id full_id running
    new_containers=()
    started_existing=()
    ids=$("${compose[@]}" ps -aq) || {
        printf '无法读取部署后 Compose 项目容器列表。\n' >&2
        return 1
    }
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        full_id=$(docker inspect --format '{{.Id}}' "$id") || {
            printf '无法读取部署后容器 ID (%s)。\n' "$id" >&2
            return 1
        }
        running=$(docker inspect --format '{{.State.Running}}' "$id") || {
            printf '无法读取部署后容器状态 (%s)。\n' "$id" >&2
            return 1
        }
        if [[ ${before_containers[$full_id]+set} != set ]]; then
            new_containers["$full_id"]=$id
        elif [[ ${before_running[$full_id]} == false && "$running" == true ]]; then
            started_existing["$full_id"]=$id
        fi
    done <<< "$ids"
}

rollback() {
    local failed=0 full_id id running
    if ((state_discovery_failed != 0)); then
        printf '回滚失败：无法完整读取部署后容器状态，未执行不安全的猜测性清理。\n' >&2
        return 1
    fi

    for full_id in "${!new_containers[@]}"; do
        id=${new_containers[$full_id]}
        if docker inspect "$id" >/dev/null 2>&1; then
            if ! docker rm -f "$id" >/dev/null; then
                printf '回滚失败：无法移除本次新增容器 %s。\n' "$id" >&2
                failed=1
            fi
        else
            printf '回滚失败：无法确认本次新增容器 %s 是否仍存在。\n' "$id" >&2
            failed=1
        fi
    done

    for full_id in "${!started_existing[@]}"; do
        id=${started_existing[$full_id]}
        running=$(docker inspect --format '{{.State.Running}}' "$id") || {
            printf '回滚失败：无法读取原本停止容器 %s 的当前状态。\n' "$id" >&2
            failed=1
            continue
        }
        if [[ "$running" == true ]] && ! docker stop "$id" >/dev/null; then
            printf '回滚失败：无法恢复原本停止容器 %s 的停止状态。\n' "$id" >&2
            failed=1
        fi
    done

    if ((failed == 0)); then
        printf '回滚完成；部署前运行中的容器未停止，数据卷和已有报告未删除。\n' >&2
    else
        printf '回滚未能完全完成；未执行额外破坏性清理。\n' >&2
    fi
    return "$failed"
}

publish_reports() {
    local stage backup report_path summary_path had_report=0 had_summary=0
    mkdir -p -- "$resolved_report_dir" || return 1
    report_path="$resolved_report_dir/report.md"
    summary_path="$resolved_report_dir/summary.csv"
    stage=$(mktemp -d "$resolved_report_dir/.p02-report-stage.XXXXXX") || return 1
    backup=$(mktemp -d "$resolved_report_dir/.p02-report-backup.XXXXXX") || {
        rm -rf -- "$stage"
        return 1
    }

    cp -- "$temp_output/report.md" "$stage/report.md" || { rm -rf -- "$stage" "$backup"; return 1; }
    cp -- "$temp_output/summary.csv" "$stage/summary.csv" || { rm -rf -- "$stage" "$backup"; return 1; }
    if [[ -f "$report_path" ]]; then cp -- "$report_path" "$backup/report.md" || { rm -rf -- "$stage" "$backup"; return 1; }; had_report=1; fi
    if [[ -f "$summary_path" ]]; then cp -- "$summary_path" "$backup/summary.csv" || { rm -rf -- "$stage" "$backup"; return 1; }; had_summary=1; fi

    if ! mv -- "$stage/report.md" "$report_path" || ! mv -- "$stage/summary.csv" "$summary_path"; then
        local restore_failed=0
        if ((had_report)); then cp -- "$backup/report.md" "$report_path" || restore_failed=1; else rm -f -- "$report_path" || restore_failed=1; fi
        if ((had_summary)); then cp -- "$backup/summary.csv" "$summary_path" || restore_failed=1; else rm -f -- "$summary_path" || restore_failed=1; fi
        if ((restore_failed)); then
            printf '报告恢复失败：report.md 或 summary.csv 可能处于不一致状态；已保留备份目录: %s\n' "$backup" >&2
            printf '未删除临时发布目录: %s\n' "$stage" >&2
            return 1
        fi
        rm -rf -- "$stage" "$backup"
        return 1
    fi
    rm -rf -- "$stage" "$backup"
}

printf '[1/4] 读取部署前服务状态...\n'
snapshot_before || exit 1

printf '[2/4] 构建 Compose 服务...\n'
if ! "${compose[@]}" build "${deploy_services[@]}"; then
    printf '部署失败：构建阶段失败；部署前服务状态未改变。\n' >&2
    exit 1
fi

printf '[3/4] 启动服务（--no-recreate）...\n'
up_rc=0
if "${compose[@]}" up -d --no-recreate "${deploy_services[@]}"; then
    up_rc=0
else
    up_rc=$?
fi
if ! collect_after; then
    state_discovery_failed=1
fi
if ((up_rc != 0)); then
    printf '部署失败：启动阶段失败。\n' >&2
    rollback || true
    exit 1
fi
if ((state_discovery_failed != 0)); then
    printf '部署失败：无法确认启动后的全部服务容器。\n' >&2
    rollback || true
    exit 1
fi

wait_for_healthy() {
    local deadline=$((SECONDS + health_timeout))
    local service ids id state container_state health_state found all_healthy
    while ((SECONDS < deadline)); do
        all_healthy=true
        for service in "${health_services[@]}"; do
            ids=$("${compose[@]}" ps -aq "$service") || {
                printf '健康检查失败：无法读取服务容器列表 (%s)。\n' "$service" >&2
                return 2
            }
            found=0
            while IFS= read -r id; do
                [[ -n "$id" ]] || continue
                found=1
                state=$(docker inspect --format '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id") || {
                    printf '健康检查失败：无法读取容器状态 (%s)。\n' "$id" >&2
                    return 2
                }
                container_state=${state%%|*}
                health_state=${state#*|}
                if [[ "$container_state" != running ]]; then
                    printf '健康检查失败：服务容器已退出 (%s, %s)。\n' "$service" "$container_state" >&2
                    return 1
                fi
                case "$health_state" in
                    healthy) ;;
                    starting) all_healthy=false ;;
                    unhealthy)
                        printf '健康检查失败：服务返回 unhealthy (%s)。\n' "$service" >&2
                        return 1
                        ;;
                    none)
                        printf '健康检查失败：服务未配置 Docker healthcheck (%s)。\n' "$service" >&2
                        return 1
                        ;;
                    *)
                        printf '健康检查失败：服务返回未知状态 %s (%s)。\n' "$health_state" "$service" >&2
                        return 1
                        ;;
                esac
            done <<< "$ids"
            if ((found == 0)); then
                printf '健康检查失败：服务容器缺失 (%s)。\n' "$service" >&2
                return 1
            fi
        done
        if [[ "$all_healthy" == true ]]; then
            return 0
        fi
        sleep "$health_interval"
    done
    printf '健康检查失败：在 %ss 内超时。\n' "$health_timeout" >&2
    return 1
}

printf '[4/4] 等待服务 healthy 并生成报告...\n'
if wait_for_healthy; then
    :
else
    health_rc=$?
    printf '部署失败：健康检查阶段失败（退出码 %s）。\n' "$health_rc" >&2
    rollback || true
    exit 1
fi

if ! temp_output=$(mktemp -d "$SCRIPT_DIR/.p02-deploy-output.XXXXXX"); then
    printf '部署失败：无法创建分析临时输出目录。\n' >&2
    rollback || true
    exit 1
fi
if ! bash "$resolved_analyze_script" --log "$resolved_log_path" --top "$TOP_N" --out "$temp_output"; then
    printf '部署失败：分析阶段失败；已有 report.md 和 summary.csv 保持不变。\n' >&2
    rollback || true
    rm -rf -- "$temp_output"
    exit 1
fi
if [[ ! -f "$temp_output/report.md" || ! -f "$temp_output/summary.csv" ]]; then
    printf '部署失败：分析未生成 report.md 和 summary.csv；已有报告保持不变。\n' >&2
    rollback || true
    rm -rf -- "$temp_output"
    exit 1
fi

if ! publish_reports; then
    printf '部署失败：正式报告发布失败；已有报告已恢复或未被替换。\n' >&2
    rollback || true
    rm -rf -- "$temp_output"
    exit 1
fi
rm -rf -- "$temp_output"

printf '部署成功\n访问地址: %s://%s:%s\n' "$access_scheme" "$access_host" "$ACCESS_PORT"
