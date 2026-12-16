#!/usr/bin/env bash
# =============================================================================
# scripts/prepare-offline.sh —— 现场离线演示的镜像准备（Issue 要求「提前准备镜像」）
#
# 现场可能断网，所以必须提前把镜像做成本地 tar：
#   1. 构建并导出 logops-web:1.0 与 mariadb:11.4
#   2. 生成 SHA256SUMS + 一键加载脚本 dist/images/load.sh
#   3. 给出「清空本地镜像后从 tar 恢复」的自检命令
#
# 用法：
#   ./scripts/prepare-offline.sh             # 导出到 dist/images/
#   ./scripts/prepare-offline.sh --check     # 只校验已有 tar 是否齐全
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$SCRIPT_DIR"

DEST="dist/images"
CHECK_ONLY=0

while (( $# )); do
    case "$1" in
        --check) CHECK_ONLY=1; shift ;;
        -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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
DB_TAG=$(env_get DB_IMAGE_TAG);   DB_TAG=${DB_TAG:-11.4}

WEB_IMAGE="logops-web:${WEB_TAG}"
DB_IMAGE="mariadb:${DB_TAG}"

file_of() { printf '%s/%s.tar.gz' "$DEST" "$(printf '%s' "$1" | tr '/:' '__')"; }

mkdir -p "$DEST"

if (( CHECK_ONLY )); then
    rc=0
    for img in "$WEB_IMAGE" "$DB_IMAGE"; do
        f=$(file_of "$img")
        if [[ -f $f ]]; then
            printf '  ✓ %-24s %s\n' "$img" "$(du -h "$f" | cut -f1)"
        else
            printf '  ✗ %-24s 缺少 %s\n' "$img" "$f"; rc=1
        fi
    done
    [[ -f "$DEST/SHA256SUMS" ]] && ( cd "$DEST" && sha256sum -c SHA256SUMS --quiet ) \
        && printf '  ✓ 校验和一致\n' || { printf '  ✗ 校验和不一致或缺失\n'; rc=1; }
    exit "$rc"
fi

printf '==> 构建交付镜像 %s\n' "$WEB_IMAGE"
docker compose build web

printf '==> 拉取数据库镜像 %s（若本地已有则跳过下载）\n' "$DB_IMAGE"
docker image inspect "$DB_IMAGE" >/dev/null 2>&1 || docker pull "$DB_IMAGE"

printf '==> 导出镜像到 %s（gzip 压缩，便于拷到演示机）\n' "$DEST"
for img in "$WEB_IMAGE" "$DB_IMAGE"; do
    f=$(file_of "$img")
    printf '    %s → %s\n' "$img" "$f"
    docker save "$img" | gzip -1 > "$f"
done

printf '==> 生成校验和与加载脚本\n'
( cd "$DEST" && sha256sum -- *.tar.gz > SHA256SUMS )

cat > "$DEST/load.sh" <<'EOS'
#!/usr/bin/env sh
# 现场离线加载：docker load -i 每个 tar.gz，无需联网
set -e
cd "$(dirname "$0")"
if command -v sha256sum >/dev/null 2>&1; then
    sha256sum -c SHA256SUMS
fi
for f in *.tar.gz; do
    printf '==> docker load -i %s\n' "$f"
    gunzip -c "$f" | docker load
done
printf '==> 完成，可以直接 docker compose up -d\n'
EOS
chmod +x "$DEST/load.sh"

printf '\n==> 离线包就绪：%s\n' "$DEST"
ls -lh "$DEST" | sed 's/^/    /'
printf '\n现场用法：\n'
printf '    cp -a dist/images /media/usb/            # 整个目录拷到演示机\n'
printf '    sh dist/images/load.sh                        # 断网也能 load\n'
printf '    docker compose up -d --wait\n'
