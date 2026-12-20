# -*- coding: utf-8 -*-
"""独立实现同一套指标，与 analyze.sh 的 summary.csv 逐项比对（误差必须为 0）。

用法: python3 verify_metrics.py <日志文件> <summary.csv> [topN]
"""
import sys
import re
from collections import Counter

LOG = sys.argv[1]
CSV = sys.argv[2]
TOP = int(sys.argv[3]) if len(sys.argv) > 3 else 10

total = 0
ips = set()
urls = Counter()
status = Counter()
hour = Counter()

for raw in open(LOG, encoding="utf-8", errors="replace"):
    line = raw.rstrip("\r\n")
    if not line.strip():
        continue
    f = line.split()
    if (len(f) < 9 or not re.fullmatch(r"[1-5][0-9]{2}", f[8])
            or not re.fullmatch(r"\[[^:]+:(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]", f[3])):
        continue
    total += 1
    ips.add(f[0])
    urls[f[6]] += 1
    status[f[8]] += 1
    ts = f[3].lstrip("[")
    hour[ts.split(":")[1]] += 1

# ---- 读 analyze.sh 的两列 CSV ----
got = {}
first = True
for line in open(CSV, encoding="utf-8-sig"):
    line = line.strip()
    if not line:
        continue
    if first:
        first = False
        if line.replace('"', "") == "metric,value":
            continue
    k, _, v = line.partition(",")
    got[k.strip()] = v.strip()

fails = []
def check(name, expect, actual):
    if expect == actual:
        print(f"  OK   {name} = {actual}")
    else:
        fails.append(f"{name}: 期望 {expect} 实际 {actual}")
        print(f"  FAIL {name} 期望 {expect} 实际 {actual}")

print("== 逐项比对（期望值由独立 Python 实现算出）==")
check("总请求数", total, int(got.get("total", -1)))
check("独立IP数", len(ips), int(got.get("unique_ips", -1)))
check("5xx 总数", sum(v for k, v in status.items() if k.startswith("5")), int(got.get("5xx", -1)))

top_sorted = sorted(urls.items(), key=lambda item: (-item[1], item[0]))
peak = max(range(24), key=lambda h: hour.get(f"{h:02d}", 0))
check("高峰小时", f"{peak:02d}" if total else "", got.get("peak_hour"))

for i, (url, cnt) in enumerate(top_sorted[:TOP], 1):
    check(f"TOP{i} URL", url.replace(",", "%2C"), got.get(f"top_{i}_url", ""))
    check(f"TOP{i} 次数", cnt, int(got.get(f"top_{i}_count", -1)))

for code, cnt in status.items():
    check(f"状态码 {code}", cnt, int(got.get(f"status_{code}", -1)))

for h in range(24):
    key = f"{h:02d}"
    check(f"小时 {key}", hour.get(key, 0), int(got.get(f"hour_{key}", -1)))

print()
if fails:
    print("结果: 不一致")
    for f in fails:
        print("  -", f)
    sys.exit(1)
print(f"结果: 全部一致，误差为 0（共 {len(fails) + 0} 项不符）")
