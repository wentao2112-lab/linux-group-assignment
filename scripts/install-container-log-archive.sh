#!/usr/bin/env bash
# =============================================================================
# scripts/install-container-log-archive.sh —— 容器日志归档任务的 crontab 安装/卸载（Issue #19）
#
# 幂等：重复安装不会产生重复任务——每次先删掉旧块（# logops-container-logs BEGIN/END）
# 再写入当前块；同一个用户 crontab 里只会存在一个归档任务。
#
# 用法：
#   bash scripts/install-container-log-archive.sh                  # 安装（每天 00:10）
#   bash scripts/install-container-log-archive.sh --show           # 查看当前任务块
#   bash scripts/install-container-log-archive.sh --uninstall      # 停用/卸载
#   bash scripts/install-container-log-archive.sh --cron-expr '* * * * *'   # 隔离环境缩短周期
# 退出码：0 成功；1 失败（没有 crontab/写入失败）；2 参数错误；3 缺依赖
# =============================================================================
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$SCRIPT_DIR"

PROG=${0##*/}
ACTION=install
CRON_EXPR="10 0 * * *"
BEGIN_MARK='# logops-container-logs BEGIN'
END_MARK='# logops-container-logs END'

usage() {
    cat <<'EOF'
用法: scripts/install-container-log-archive.sh [选项]

  --show                 打印当前 crontab 里的归档任务块
  --uninstall            删除归档任务块（停用）
  --cron-expr "<表达式>" 自定义 cron 表达式（默认 "10 0 * * *"，即每天 00:10）
  -h, --help             显示本帮助

任务内容：cd <仓库绝对路径> && bash ./scripts/archive-container-logs.sh >> data/logs/container-archive.log 2>&1
说明：需要当前用户有 docker 权限；写系统时区（建议 Asia/Shanghai）；重复安装只会保留一个块。
EOF
}

while (( $# )); do
    case "$1" in
        --show) ACTION=show; shift ;;
        --uninstall) ACTION=uninstall; shift ;;
        --cron-expr) [[ $# -ge 2 ]] || { usage >&2; exit 2; }; CRON_EXPR=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) printf '%s: 未知选项 %s\n' "$PROG" "$1" >&2; usage >&2; exit 2 ;;
    esac
done

# cron 表达式必须是 5 个字段
read -r -a _fields <<<"$CRON_EXPR"
if [[ ${#_fields[@]} -ne 5 ]]; then
    printf '%s: --cron-expr 需要 5 个字段，收到 %q\n' "$PROG" "$CRON_EXPR" >&2
    exit 2
fi

command -v crontab >/dev/null 2>&1 || { printf '%s: 缺少 crontab（sudo apt install cron）\n' "$PROG" >&2; exit 3; }

# 现有 crontab（没有则视为空；crontab -l 在空时会返回 1）
current=$(crontab -l 2>/dev/null || true)

# 去掉旧的归档任务块
filtered=$(printf '%s\n' "$current" | awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip { print }
')

if [[ $ACTION == show ]]; then
    printf '%s\n' "$current" | awk -v b="$BEGIN_MARK" -v e="$END_MARK" '
        $0 == b { inside = 1; print; next }
        inside { print; if ($0 == e) exit }
    '
    exit 0
fi

if [[ $ACTION == uninstall ]]; then
    printf '%s\n' "$filtered" | crontab - || { printf '%s: 写入 crontab 失败\n' "$PROG" >&2; exit 1; }
    printf '已卸载容器日志归档任务（其余 crontab 条目保留）\n'
    exit 0
fi

block=$(cat <<EOF
$BEGIN_MARK
$CRON_EXPR cd "$SCRIPT_DIR" && bash ./scripts/archive-container-logs.sh >> data/logs/container-archive.log 2>&1
$END_MARK
EOF
)

if [[ -n $filtered ]]; then
    printf '%s\n%s\n' "$filtered" "$block" | crontab - || { printf '%s: 写入 crontab 失败\n' "$PROG" >&2; exit 1; }
else
    printf '%s\n' "$block" | crontab - || { printf '%s: 写入 crontab 失败\n' "$PROG" >&2; exit 1; }
fi

printf '已安装容器日志归档任务：%s\n' "$CRON_EXPR"
printf '  仓库：%s\n' "$SCRIPT_DIR"
printf '  输出：%s/data/logs/container-archive.log\n' "$SCRIPT_DIR"
printf '  查看：bash scripts/install-container-log-archive.sh --show\n'
printf '  停用：bash scripts/install-container-log-archive.sh --uninstall\n'
