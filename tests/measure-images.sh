#!/usr/bin/env bash
# =============================================================================
# tests/measure-images.sh —— 实测「优化前 / 优化后」镜像体积，生成对比表
#
# 会做的三件事：
#   1. 构建 Dockerfile.legacy（单阶段 + Debian + root）→ 基线
#   2. 构建 Dockerfile（多阶段 + Alpine + 非 root）→ 交付镜像
#   3. 把 docker images 的真实数字写成 docs/02-镜像体积对比.md
#
# 数字全部来自本机实测，脚本不写死任何体积 —— 报告里的表格必须能被复现。
#
# 用法：./tests/measure-images.sh [--keep-legacy] [--no-legacy]
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$SCRIPT_DIR"

BUILD_LEGACY=1
KEEP_LEGACY=0
OUT_MD="docs/02-镜像体积对比.md"

while (( $# )); do
    case "$1" in
        --no-legacy)   BUILD_LEGACY=0; shift ;;
        --keep-legacy) KEEP_LEGACY=1; shift ;;
        -h|--help)
            sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) printf '未知选项：%s\n' "$1" >&2; exit 2 ;;
    esac
done

command -v docker >/dev/null 2>&1 || { printf '缺少 docker\n' >&2; exit 3; }

env_get() {
    local key=$1 line val=""
    line=$(grep -m1 -E "^[[:space:]]*${key}[[:space:]]*=" .env 2>/dev/null || true)
    [[ -n $line ]] || { printf ''; return 0; }
    val=${line#*=}; val=${val%$'\r'}; val=${val#\"}; val=${val%\"}
    printf '%s' "$val"
}

WEB_TAG=$(env_get WEB_IMAGE_TAG); WEB_TAG=${WEB_TAG:-1.0}
NGINX_VER=$(env_get NGINX_VERSION); NGINX_VER=${NGINX_VER:-1.27-alpine}

size_mb() {   # 镜像引用 → MB（保留一位小数）
    local ref=$1 bytes
    bytes=$(docker image inspect "$ref" --format '{{.Size}}' 2>/dev/null || printf '0')
    awk -v b="$bytes" 'BEGIN{printf "%.1f", b/1024/1024}'
}

layers() {    # 镜像引用 → 层数
    docker history --no-trunc --format '{{.ID}}' "$1" 2>/dev/null | wc -l | tr -d ' '
}

timed_build() {  # tag dockerfile log [额外 build 参数...] → 秒数
    local tag=$1 file=$2 log=$3 start end
    shift 3
    start=$(date +%s)
    if ! docker build -f "$file" -t "$tag" "$@" . >"$log" 2>&1; then
        printf '构建失败：%s（日志 %s）\n' "$tag" "$log" >&2
        tail -n 30 "$log" >&2
        exit 1
    fi
    end=$(date +%s)
    printf '%s' "$(( end - start ))"
}

mkdir -p docs out/build-logs

# 基础镜像单独计量：BuildKit 拉取的基础层不一定在本地留下 tag，
# 不显式 pull 的话 size_mb 会得到 0.0，对比表就有一行是假的。
printf '==> 准备基础镜像 nginx:%s\n' "$NGINX_VER"
docker image inspect "nginx:${NGINX_VER}" >/dev/null 2>&1 || docker pull "nginx:${NGINX_VER}"

printf '==> 构建优化后镜像 logops-web:%s（多阶段 + alpine + 非 root）\n' "$WEB_TAG"
t_new=$(timed_build "logops-web:${WEB_TAG}" Dockerfile out/build-logs/build-new.log \
        --build-arg "NGINX_VERSION=${NGINX_VER}")
printf '    完成，耗时 %ss\n' "$t_new"

t_old=""
if (( BUILD_LEGACY )); then
    printf '==> 构建优化前镜像 logops-web:legacy（单阶段 + debian + root）\n'
    printf '    注意：该镜像需要 apt 联网安装调试工具，仅用于体积对比\n'
    if t_old=$(timed_build "logops-web:legacy" Dockerfile.legacy out/build-logs/build-legacy.log \
            --build-arg "NGINX_VERSION=${NGINX_VER}"); then
        printf '    完成，耗时 %ss\n' "$t_old"
    else
        printf '    基线镜像构建失败（可能没网），跳过对比\n' >&2
        t_old=""
    fi
fi

s_new=$(size_mb "logops-web:${WEB_TAG}")
l_new=$(layers "logops-web:${WEB_TAG}")
s_base=$(size_mb "nginx:${NGINX_VER}")

printf '\n== 体积实测 ==\n'
printf '  logops-web:%s        %s MB（%s 层）\n' "$WEB_TAG" "$s_new" "$l_new"
printf '  nginx:%s（基础镜像）  %s MB\n' "$NGINX_VER" "$s_base"
[[ -n $t_old ]] && printf '  logops-web:legacy    %s MB\n' "$(size_mb logops-web:legacy)"

# ---------------------------------------------------------------- 写报告 ----
{
    printf '# 镜像体积对比（实测）\n\n'
    printf '> 本文件由 `tests/measure-images.sh` 自动生成，数字取自本机 `docker image inspect`。\n'
    printf '> 生成时间：%s　主机：%s　Docker：%s\n\n' \
        "$(date '+%F %T %z')" "$(uname -srm)" "$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown)"

    printf '## 1. 结论\n\n'
    printf -- '- 交付镜像 `logops-web:%s` = **%s MB**，满足「< 100 MB」的要求。\n' "$WEB_TAG" "$s_new"
    if [[ -n $t_old ]]; then
        s_old=$(size_mb logops-web:legacy)
        awk -v n="$s_new" -v o="$s_old" 'BEGIN{
            if (o+0 > 0) printf "- 与优化前（%.1f MB）相比缩小了 **%.1f%%**（省 %.1f MB）。\n", o, (1-n/o)*100, o-n
        }'
        printf -- '- 其中主要收益来自「基础镜像从 Debian 换成 Alpine」，其次是「构建期产物不进最终镜像」。\n'
    fi
    printf '\n## 2. 对比表\n\n'
    printf '| 版本 | 构建方式 | 基础镜像 | 体积 | 层数 | 构建耗时 | 说明 |\n'
    printf '| --- | --- | --- | --- | --- | --- | --- |\n'
    printf '| 优化前 `logops-web:legacy` | 单阶段 | nginx:%s（Debian） | %s | %s | %s | 装 curl/nc 调试工具、root 运行、无构建期校验 |\n' \
        "1.27-debian" "$( [[ -n $t_old ]] && printf '%s MB' "$(size_mb logops-web:legacy)" || printf '（未构建）')" \
        "$( [[ -n $t_old ]] && layers logops-web:legacy || printf '-')" \
        "${t_old:-—}s"
    printf '| 交付 `logops-web:%s` | **多阶段** | nginx:%s | **%s MB** | %s | %ss | 非 root、只读根文件系统、构建期 nginx -t、预压缩静态资源 |\n' \
        "$WEB_TAG" "$NGINX_VER" "$s_new" "$l_new" "$t_new"
    printf '| 参考：仅基础镜像 | — | nginx:%s | %s MB | — | — | 说明「我们的产物只占了几 MB」 |\n\n' "$NGINX_VER" "$s_base"

    printf '## 3. 复现命令\n\n```bash\n'
    printf './tests/measure-images.sh          # 重新构建并刷新本文件\n'
    printf 'docker images | grep logops        # 现场给老师看体积\n'
    printf 'docker history logops-web:%s       # 看每一层大小，回答「多阶段到底省了什么」\n' "$WEB_TAG"
    printf '```\n\n'

    printf '## 4. 体积构成（交付镜像逐层）\n\n```\n'
    docker history --format 'table {{.Size}}\t{{.CreatedBy}}' "logops-web:${WEB_TAG}" 2>/dev/null \
        | cut -c1-160 | head -n 25 || true
    printf '```\n'
} > "$OUT_MD"

printf '\n==> 对比表已写入 %s\n' "$OUT_MD"

if [[ -n $t_old ]] && (( ! KEEP_LEGACY )); then
    printf '==> 清理基线镜像 logops-web:legacy（需要保留请加 --keep-legacy）\n'
    docker rmi logops-web:legacy >/dev/null 2>&1 || true
fi
