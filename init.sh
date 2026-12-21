#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_EXAMPLE="$SCRIPT_DIR/.env.example"
ENV_FILE="$SCRIPT_DIR/.env"

usage() {
    cat <<'EOF'
用法: ./init.sh [-h|--help]

在项目目录创建 data/logs、out、conf，并从 .env.example 生成 .env。
需要能够连接 Docker 服务。已有 .env 只校验，不覆盖。
EOF
}

fail() {
    local message=$1
    local code=${2:-1}
    printf '错误: %s\n' "$message" >&2
    exit "$code"
}

if (( $# > 1 )); then
    usage >&2
    fail '参数过多，只支持单独使用 -h 或 --help' 2
fi
if (( $# == 1 )); then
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
fi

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

if ! docker info >/dev/null; then
    fail '无法连接 Docker 服务，请检查服务是否启动以及当前用户的访问权限'
fi

if ! mkdir -p "$SCRIPT_DIR/data/logs" "$SCRIPT_DIR/conf" ||
   ! mkdir -p -m 755 "$SCRIPT_DIR/out"; then
    fail '无法创建 data/logs、out 或 conf 初始化目录' 1
fi

# 按 deploy.sh 的 KEY=VALUE 格式读取，不执行配置，也不输出密码值。
validate_env() {
    local file=$1 label=$2 line key value quote
    local -A values=()
    [[ -r "$file" ]] || fail "$label 不可读，请检查文件权限"
    [[ -s "$file" ]] || fail "$label 为空，请检查配置"

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        if [[ ! "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            fail "$label 包含格式错误的配置，请使用 KEY=VALUE"
        fi
        key=${BASH_REMATCH[1]}
        value=${BASH_REMATCH[2]}
        [[ ! -v "values[$key]" ]] || fail "$label 重复定义了 $key"

        quote=${value:0:1}
        if [[ "$quote" == '"' || "$quote" == "'" ]]; then
            [[ ${#value} -ge 2 && ${value: -1} == "$quote" ]] ||
                fail "$label 中 $key 的引号未闭合"
            value=${value:1:-1}
        fi
        if [[ $key == *_PASSWORD ]]; then
            [[ "$value" =~ [^[:space:]] ]] || fail "$label 中 $key 为空"
            if [[ "$value" =~ ^[[:space:]]*(replace-me|__CHANGE_ME__)[[:space:]]*$ ]]; then
                fail "$label 中 $key 仍为占位密码，请手动修改"
            fi
        fi
        values[$key]=$value
    done < "$file" || fail "无法读取 $label"

    # deploy.sh 和正式 compose.yml 启动时需要的配置。
    for key in COMPOSE_PROJECT_NAME COMPOSE_FILE DEPLOY_SERVICES ANALYZE_SCRIPT \
               LOG_PATH TOP_N REPORT_DIR ACCESS_PORT DB_PASSWORD DB_ROOT_PASSWORD; do
        [[ ${values[$key]:-} =~ [^[:space:]] ]] || fail "$label 缺少有效配置: $key"
    done
    [[ ${values[TOP_N]} =~ ^[1-9][0-9]*$ ]] || fail "$label 中 TOP_N 必须是正整数"
    local port=${values[ACCESS_PORT]}
    if [[ ! $port =~ ^[0-9]{1,5}$ ]] || (( 10#$port < 1 || 10#$port > 65535 )); then
        fail "$label 中 ACCESS_PORT 必须是 1 到 65535 之间的整数"
    fi
}

if [[ -L "$ENV_FILE" && ! -e "$ENV_FILE" ]] || [[ -e "$ENV_FILE" && ! -f "$ENV_FILE" ]]; then
    fail ".env 路径已被非普通文件占用: $ENV_FILE" 1
fi
if [[ -f "$ENV_FILE" ]]; then
    validate_env "$ENV_FILE" '.env'
    printf '.env 已存在，跳过\n'
    exit 0
fi

[[ -f "$ENV_EXAMPLE" ]] || fail "找不到配置模板: $ENV_EXAMPLE" 1

generate_password() {
    local generated=''
    if command -v openssl >/dev/null 2>&1 && generated=$(openssl rand -hex 24); then
        :
    else
        generated=$(od -An -N24 -tx1 /dev/urandom | tr -d '[:space:]') ||
            fail '无法生成随机密码，请检查 OpenSSL 或 /dev/urandom'
    fi
    [[ ${#generated} -ge 32 ]] || fail '无法生成足够长度的随机密码' 1
    printf '%s\n' "${generated:0:32}"
}

password_names=$(awk -F= '
    /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*_PASSWORD[[:space:]]*=/ {
        key=$1
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
        print key
    }
' "$ENV_EXAMPLE") || fail '无法从 .env.example 读取密码变量'
[[ -n "$password_names" ]] || fail '.env.example 中没有可替换的 *_PASSWORD 变量'
mapfile -t password_keys <<< "$password_names"

declare -A password_values=()
for password_key in "${password_keys[@]}"; do
    password_values["$password_key"]=$(generate_password)
done

umask 077
tmp_env=$(mktemp "$SCRIPT_DIR/.env.tmp.XXXXXX") ||
    fail '无法创建临时配置文件，请检查项目目录权限和磁盘空间'
cleanup() {
    rm -f -- "$tmp_env"
}
trap cleanup EXIT

while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*= ]]; then
        key=${BASH_REMATCH[1]}
        if [[ ${password_values[$key]+set} == set ]]; then
            line="$key=${password_values[$key]}"
        fi
    fi
    printf '%s\n' "$line" || fail '无法写入临时配置文件，请检查磁盘空间'
done < "$ENV_EXAMPLE" > "$tmp_env" || fail '无法打开配置模板或临时文件'

validate_env "$tmp_env" '新生成的 .env'
mv -- "$tmp_env" "$ENV_FILE" || fail '无法保存 .env，请检查项目目录权限'
trap - EXIT
printf '初始化完成: %s\n' "$ENV_FILE"
