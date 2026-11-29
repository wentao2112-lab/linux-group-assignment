# -*- coding: utf-8 -*-
"""独立实现同样的 6 类指标，与 analyze.sh 的输出逐项比对（误差必须为 0）。

用法: python verify_metrics.py <日志文件> <summary.csv> [topN]
"""
import csv
import re
import sys
from collections import Counter

LOG = sys.argv[1]
CSV = sys.argv[2]
TOP = int(sys.argv[3]) if len(sys.argv) > 3 else 10

LINE = re.compile(r'^(\S+) \S+ \S+ \[([^\]]+)\] "(\S+) (\S+) \S+" (\d{3}) ')

total = 0
ips = set()
urls = Counter()
status = Counter()
hour = Counter()
five = Counter()

for raw in open(LOG, encoding="utf-8", errors="replace"):
    line = raw.rstrip("\r\n")
    if not line:
        continue
    total += 1
    m = LINE.match(line)
    if not m:
        continue
    ip, ts, method, path, st = m.groups()
    ips.add(ip)
    urls[path] += 1
    status[st] += 1
    hour[int(ts.split(":")[1])] += 1
    if st.startswith("5"):
        five[(st, path)] += 1

expected_top = urls.most_common()

# ---- 读 analyze.sh 的产物 ----
rows = list(csv.reader(open(CSV, encoding="utf-8-sig")))
header, rows = rows[0], rows[1:]
got = {"总览": {}, "TOP_URL": [], "状态码": {}, "小时": {}}
for cat, item, val in rows:
    if cat == "总览":
        got["总览"][item] = val
    elif cat == "TOP_URL":
        got["TOP_URL"].append((item, int(val)))
    elif cat == "状态码":
        got["状态码"][item] = int(val)
    elif cat == "小时":
        got["小时"][item] = int(val)

fails = []
def check(name, expect, actual):
    ok = expect == actual
    if not ok:
        fails.append(f"{name}: 期望 {expect} 实际 {actual}")
    print(("  OK   " if ok else "  FAIL ") + name + f" = {actual}")

print("== 逐项比对（期望值由独立 Python 实现算出）==")
check("总请求数", total, int(got["总览"]["总请求数"]))
check("独立IP数", len(ips), int(got["总览"]["独立IP数"]))
check("5xx总数", sum(v for k, v in status.items() if k.startswith("5")), int(got["总览"]["5xx总数"]))

# TOP N：按次数降序比较，次数相同则比集合
sort_key = lambda c: (-c[1], c[0])
exp_top = sorted(expected_top[:TOP], key=sort_key)
got_top = sorted([(k.split(":", 1)[1], v) for k, v in got["TOP_URL"]], key=sort_key)
check(f"TOP{TOP} URL 及次数", exp_top, got_top)

check("状态码分布", dict(status), got["状态码"])
check("按小时趋势(24格)", {f"{h:02d}": hour.get(h, 0) for h in range(24)}, got["小时"])

print()
if fails:
    print("结果: 不一致")
    for f in fails:
        print("  -", f)
    sys.exit(1)
print("结果: 6 类指标全部一致，误差为 0")
