# -*- coding: utf-8 -*-
"""生成 nginx combined 格式样例访问日志，用于 analyze.sh 的自测。

用法: python gen_sample_log.py [行数] [输出文件]
默认: 100000 行 -> data/logs/access.log
"""
import random
import sys
from datetime import datetime, timedelta

LINES = int(sys.argv[1]) if len(sys.argv) > 1 else 100000
OUT = sys.argv[2] if len(sys.argv) > 2 else "data/logs/access.log"

random.seed(20241129)

# 2400 个稳定 IP，保证"独立 IP 数"这个指标可人工核对
IPS = [f"203.0.{i // 256}.{i % 256}" for i in range(2400)]

URLS = [
    ("/index.html", 30), ("/course/list", 14), ("/course/detail", 11),
    ("/static/app.css", 9), ("/static/app.js", 8), ("/api/report/summary", 7),
    ("/login", 5), ("/favicon.ico", 4), ("/download/lab.pdf", 3),
    ("/admin/console", 2), ("/search", 2), ("/healthz", 1),
    ("/api/v1/notify", 1), ("/old/page.html", 1),
]
URL_POOL = [u for u, w in URLS for _ in range(w)]

STATUS = [(200, 88), (304, 6), (301, 2), (404, 2), (403, 1), (500, 0.6), (502, 0.3), (503, 0.1)]
STATUS_POOL = [s for s, w in STATUS for _ in range(max(1, int(w * 10)))]

# 高峰在 13 点，凌晨最少
HOUR_WEIGHTS = [1, 1, 1, 1, 2, 3, 6, 9, 12, 13, 12, 11,
                10, 20, 14, 12, 11, 10, 9, 8, 7, 5, 3, 2]

UAS = [
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
    "curl/8.4.0",
]

base = datetime(2024, 11, 25, 0, 0, 0)
lines = []
for _ in range(LINES):
    ip = random.choice(IPS)
    url = random.choice(URL_POOL)
    status = random.choice(STATUS_POOL)
    hour = random.choices(range(24), weights=HOUR_WEIGHTS)[0]
    ts = base + timedelta(hours=hour, minutes=random.randint(0, 59), seconds=random.randint(0, 59))
    ua = random.choice(UAS)
    lines.append(
        f'{ip} - - [{ts.strftime("%d/%b/%Y:%H:%M:%S")} +0800] '
        f'"GET {url} HTTP/1.1" {status} {random.randint(120, 9000)} "-" "{ua}"'
    )

import os
os.makedirs(os.path.dirname(OUT) or ".", exist_ok=True)
with open(OUT, "w", encoding="utf-8", newline="\n") as f:
    f.write("\n".join(lines) + "\n")
print(f"已生成 {LINES} 行 -> {OUT}")
