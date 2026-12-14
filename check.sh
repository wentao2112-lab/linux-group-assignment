#!/bin/bash
# check.sh 巡检脚本：磁盘、内存、容器、web端口
ALERT_LOG="./alert.log"
WEB_PORT=8000

# 初始化标记
ok=1

# 1. 磁盘使用率（阈值 85%）
disk_usage=$(df -P / | awk 'NR==2 {print $5}' | sed 's/%//')
if [ "$disk_usage" -gt 85 ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ALERT: 根磁盘使用率过高: ${disk_usage}%" >> "$ALERT_LOG"
    ok=0
fi

# 2. 内存使用率（阈值 90%）
mem_total=$(free | awk '/Mem:/ {print $2}')
mem_used=$(free | awk '/Mem:/ {print $3}')
mem_pct=$(( mem_used * 100 / mem_total ))
if [ "$mem_pct" -gt 90 ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ALERT: 内存使用率过高: ${mem_pct}%" >> "$ALERT_LOG"
    ok=0
fi

# 3. 容器检测：先判断docker命令是否存在，不存在则跳过容器检查
if command -v docker &> /dev/null; then
    if ! docker ps --format '{{.Names}}' | grep -q "web"; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] ALERT: web 容器未运行" >> "$ALERT_LOG"
        ok=0
    fi
else
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] INFO: docker 未安装，跳过容器巡检" >> "$ALERT_LOG"
fi

# 4. web 端口检测，改用 nc 兼容，也可以换成 ss
if ! nc -z 127.0.0.1 "${WEB_PORT}" 2>/dev/null; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ALERT: web 端口 ${WEB_PORT} 未监听" >> "$ALERT_LOG"
    ok=0
fi

if [ "$ok" -eq 0 ]; then
    exit 1
else
    exit 0
fi

