#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_EXAMPLE="$SCRIPT_DIR/.env.example"
ENV_FILE="$SCRIPT_DIR/.env"

usage() {
    cat <<'EOF'
用法: ./init.sh [--help]

在项目目录创建 data/logs、out、conf，并从 .env.example 生成 .env。
已有 .env 时保持原文件不变。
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

if ! command -v bash >/dev/null 2>&1; then
    fail '缺少依赖: Bash' 1
fi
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
if ! command -v awk >/dev/null 2>&1; then
    fail '缺少依赖: awk' 1
fi

if ! mkdir -p "$SCRIPT_DIR/data/logs" "$SCRIPT_DIR/out" "$SCRIPT_DIR/conf"; then
    fail '无法创建 data/logs、out 或 conf 初始化目录' 1
fi

if [[ -L "$ENV_FILE" && ! -e "$ENV_FILE" ]] || [[ -e "$ENV_FILE" && ! -f "$ENV_FILE" ]]; then
    fail ".env 路径已被非普通文件占用: $ENV_FILE" 1
fi
if [[ -f "$ENV_FILE" ]]; then
    printf '.env 已存在，跳过\n'
    exit 0
fi

[[ -f "$ENV_EXAMPLE" ]] || fail "找不到配置模板: $ENV_EXAMPLE" 1

generate_password() {
    local generated=''
    if command -v openssl >/dev/null 2>&1 && generated=$(openssl rand -hex 24); then
        :
    else
        generated=$(od -An -N24 -tx1 /dev/urandom | tr -d '[:space:]')
    fi
    [[ ${#generated} -ge 32 ]] || fail '无法生成足够长度的随机密码' 1
    printf '%s\n' "${generated:0:32}"
}

mapfile -t password_keys < <(awk -F= '
    /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*_PASSWORD[[:space:]]*=/ {
        key=$1
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
        print key
    }
' "$ENV_EXAMPLE")
(( ${#password_keys[@]} > 0 )) || fail '.env.example 中没有可替换的 *_PASSWORD 变量' 1

declare -A password_values=()
for password_key in "${password_keys[@]}"; do
    password_values["$password_key"]=$(generate_password)
done

umask 077
tmp_env=$(mktemp "$SCRIPT_DIR/.env.tmp.XXXXXX")
cleanup() {
    rm -f -- "$tmp_env"
}
trap cleanup EXIT

while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*= ]]; then
        key=${BASH_REMATCH[1]}
        if [[ ${password_values[$key]+set} == set ]]; then
            printf '%s=%s\n' "$key" "${password_values[$key]}" >> "$tmp_env"
            continue
        fi
    fi
    printf '%s\n' "$line" >> "$tmp_env"
done < "$ENV_EXAMPLE"

mv -- "$tmp_env" "$ENV_FILE"
trap - EXIT
printf '初始化完成: %s\n' "$ENV_FILE"
