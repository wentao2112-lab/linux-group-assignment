# M2 analyze.sh 验收说明（脚本开发 B）

对应 Issue #2。本目录是 analyze.sh 的小样本、手工核对命令与验收证据。

## 一、手工核对（老师现场抽查用）

样本日志 `tests/script-b/data/sample-access.log` 共 20 行，指标全部为整数，可当场心算核对。

### 复现命令

```bash
bash tests/script-b/verify.sh                 # 40 项自动断言，一次跑完
./analyze.sh --log tests/script-b/data/sample-access.log --top 3 --out /tmp/sb
cat /tmp/sb/report.md                        # 报表
cat /tmp/sb/summary.csv                      # 汇总
```

### 三项可现场抽查的指标（附手工命令与期望值）

**① 总请求数 = 20 / 独立 IP 数 = 5**

```bash
wc -l < tests/script-b/data/sample-access.log                 # 期望 20
awk '{print $1}' tests/script-b/data/sample-access.log \
  | sort -u | wc -l                                            # 期望 5
```

**② TOP 3 URL = /index.html 10 次、/api/status 8 次、/missing 2 次**

```bash
awk '{print $7}' tests/script-b/data/sample-access.log \
  | sort | uniq -c | sort -rn | head -3
```

**③ 5xx 明细 = 共 3 条（/api/status 上 500 两条、503 一条）**

```bash
awk '$9 ~ /^5/ {print $9, $7}' tests/script-b/data/sample-access.log | sort | uniq -c
```

补充可抽查项：状态码分布（200×14、404×2、500×2、503×1、301×1）、按小时趋势（09 时 8 次、13 时 7 次、22 时 5 次、其余 0）、高峰时段 09 时。

## 二、十万行规模验证

```bash
bash tests/script-b/run_big_check.sh
```

生成 10 万行样例日志 → 分析 → 用独立 Python 实现重算同样 6 类指标并逐项比对。
最近一次结果：**6 类指标全部一致，误差为 0**。

## 三、产物

| 文件 | 说明 |
| --- | --- |
| `out/report.md` | 六类指标报表（Markdown 表格） |
| `out/summary.csv` | 两列 `metric,value`，可与 JSON 对照 |
| `out/summary.json` | 结构化数据，供仓库内 `dashboard/` 看板读取 |
| `out/report-snapshot.html` | 离线快照，数值内嵌、双击可看；供断网/无容器/未发布 json 时核对指标 |

## 四、与 Script A 的对接

- `deploy.sh` 先在临时目录生成上表四个文件，全部非空后发布到 `REPORT_DIR`。
- `make report` 从配置读取日志路径、TOP N 和输出目录，直接调用分析脚本。
- 参数：`--log` 必填；`--top` 默认 10；`--out` 默认 out；`--help` 退出 0。
- 退出码：`0` 成功；`1` 运行期错误（日志不可读、解压失败、输出不可写）；`2` 用法错误（缺参、未知参数、`--top` 非法）。
- 路径按**调用方当前目录**解析（脚本不自行 `cd`），deploy.sh 传绝对路径、Makefile 先 `cd` 到仓库根，两种方式都成立。

## 五、看板托管

NGINX 在 `/dashboard/` 提供看板，优先读取 `/report/summary.json`。无容器时直接打开 `out/report-snapshot.html`。

## 六、空日志与高去重回归（2026-12 验收整改）

- **空日志**：没有任何请求时，访问高峰显示 `—`，`summary.csv` 与 `summary.json` 的 `peak_hour` 留空；
  仍保留 24 小时趋势（全 0）。仅有一条 00 点请求时正常显示 `00时(1次)`，`peak_hour` 为 `00`。
- **高去重 URL**：40,000 个不同路径、200 个 IP、每 4 条一个 503，`analyze.sh --top 10` 退出码 0（非 141），
  总请求 40000 / 独立 IP 200 / 5xx 10000，与独立 Python 核算一致。

```bash
bash tests/script-b/verify.sh            # 含空日志、单条 00 点、普通样本共 53 项断言
bash tests/script-b/verify_highcard.sh   # 40,000 不同 URL 回归
```

## 七、证据文件

`evidence/` 目录：

- `verify-sample.txt`：小样本 40 项断言输出
- `verify-100k.txt`：十万行交叉校验输出
- `report-sample.md`、`summary-sample.csv`、`report-snapshot-sample.html`：小样本三件产物原样
