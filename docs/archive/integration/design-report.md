# logops 日志分析与部署设计报告

《Unix与Linux系统》课程设计。目标环境为 Ubuntu 22.04、Docker Engine 24 和 Docker Compose v2。报告以集成提交 [`8892e79`](https://github.com/wentao2112-lab/linux-group-assignment/commit/8892e79) 和 2026 年 12 月 13 日的 Ubuntu 联调为基线。文中的实测结果保留各自的环境和输入来源，课程正式验收统一记录在 [14 项验收清单](acceptance.md)。

## 一、需求与范围

本项目把 NGINX 访问日志的整理、统计和展示串成一套可重复的流程。使用者在 Ubuntu 上准备日志，执行初始化和部署脚本，即可查看访问总量、独立 IP、热点页面、状态码、5xx 明细和小时趋势。看板用于浏览汇总，Markdown 和 CSV 用于阅读、复核和导出。

课程必做范围覆盖 M1 初始化、M2 日志分析、M3 容器镜像、M4 Compose 编排和 M5 部署与巡检。扩展交付包括静态看板、备份恢复、日志轮转和 Makefile 入口。样例数据由脚本离线生成，分析以 NGINX combined 格式文件为输入。MariaDB 用于编排、卷持久化和备份恢复演练，分析结果保存在宿主机文件中。

## 二、总体设计

宿主机负责准备配置和日志、运行 Bash 脚本并写入报告。Compose 管理 Web 与数据库服务的启动、健康检查和挂载。浏览器通过 NGINX 读取静态页面和报表。

```mermaid
flowchart LR
    Sample[样例生成器或导入日志] --> Input[data/logs 访问日志]
    Init[init.sh] --> Env[.env 本地配置]
    Env --> Deploy[deploy.sh]
    Deploy --> Compose[Docker Compose]
    Compose --> Web[NGINX Web 容器]
    Compose --> DB[MariaDB 容器]
    Deploy --> Analyze[analyze.sh]
    Input --> Analyze
    Analyze --> Reports[out 报告目录]
    Reports -->|只读挂载| Web
    Web --> Browser[浏览器看板]
    DB --> Volume[数据库命名卷]
```

`analyze.sh` 生成 Markdown、CSV、JSON 和离线 HTML 快照。部署脚本先让分析器写到临时目录，再发布到 Web 所读取的报告目录。当前版本在四个文件全部非空后逐个替换，最后更新 JSON。把分析与展示分开后，可以直接对同一日志核对报表内容，也可以单独复测 Web 的静态文件服务。

## 三、脚本设计

| 模块 | 参数和流程 | 失败处理及当前状态 |
| --- | --- | --- |
| M1 `init.sh` | 检查 Bash、Docker、Compose v2 和 awk，创建 `data/logs/`、`out/`、`conf/`。从 `.env.example` 生成 `.env`，给 `*_PASSWORD` 配随机值。已有配置时校验并保留。 | 缺少依赖时输出错误并结束。已有独立环境的初始化和幂等证据，目标环境干净克隆后检查两次校验和仍待验收。 |
| M2 `analyze.sh` | 接收 `--log`、`--top`、`--out`。剔除空行并用 awk 按 IP、URL、状态码及小时聚合。URL 和 5xx 明细按次数排序。 | 样例测试覆盖帮助、参数和日志读取异常。常规 10 万行已实测，高去重 URL 输入的退出 `141` 修复仍待验收。 |
| M5 `deploy.sh` | 读 `.env` 和调用方覆盖变量，执行 `build`、`up -d --no-recreate`，等待健康后把分析结果写入临时目录。 | 记录部署前容器状态。失败时仅在当前项目范围内回滚本次新增或启动的容器。四个已发布报表有备份和恢复路径。完整产物发布及目标环境失败回滚待验收。 |
| M5 巡检与定时任务 | `check.sh` 检查磁盘、内存、容器及必要端口。课程口径为磁盘使用率超过 80%、内存使用率超过 90% 则告警。cron 模板每 5 分钟巡检，每天 00:05 执行 `make report`。 | **待验收**。需在目标机器安装 cron 模板后复测。停掉 `web` 后应退出 `1` 并向 `alert.log` 写入时间及原因。 |
| Makefile | 把构建、启动、巡检和报告封装为 `build`、`up`、`check` 和 `report`。`sample-logs` 准备统一演示数据。 | `make check` 依赖正式巡检脚本。四目标需在同一目标环境一起复验。 |

Combined 日志按空格取客户端 IP、时间、URL、状态码，分别对应 `$1`、`$4`、`$7`、`$9`。独立 IP 按去重后的地址计数，5xx 按状态码计数，小时趋势从时间字段提取小时后汇总。人工核对使用同一份输入文件和相同字段口径。

## 四、容器与编排

Web 镜像以 `nginx:1.27-alpine` 为基础。构建阶段校验 NGINX 配置并预压缩静态文件，运行阶段复制所需内容，使用镜像内 `nginx` 用户监听容器端口 8080。Web 探针检查 `/healthz` 与 `/dashboard/`，JSON 数据接口作为单独的应用验收项。

Compose 默认启动 `web` 和 `db`，只发布 Web 端口。NGINX 配置、看板文件、日志和 `out/` 报告目录以只读方式挂载到 Web 容器。MariaDB 的数据存放在 `logops_db_data` 命名卷，数据库端口在 Compose 网络内供服务使用。容器日志采用 `json-file`，默认 `max-size=10m`、`max-file=3`。宿主日志另有按日轮转、保留最近 7 份的模板，过期清理需在目标环境验证。

| 指标 | 已有证据 | 正式验收状态 |
| --- | --- | --- |
| 镜像体积与用户 | [容器模块记录](../../验收记录-实测.md)在 Windows Docker Desktop 29.7.2 中记录镜像从 284 MB 降至 73.8 MB，`whoami` 为 `nginx`。 | Ubuntu 22.04 / Docker 24 的体积与非 root 输出待验收。课程要求低于 300 MB，组内优化目标低于 100 MB。 |
| 容器健康 | 12 月 13 日 Ubuntu 联调中 `web`、`db` 均为 `healthy`。 | 最终 `main` 干净部署后复测。 |
| 数据恢复 | [备份与恢复演练](../../03-备份恢复演练记录.md)记录了在历史环境将测试表恢复至 500 行，并与基线校验值一致。 | Ubuntu 目标环境的 `make drill`、挂载及重启持久化待验收。 |

## 五、关键问题与解决

### 样例日志只生成 36 行

**现象。** 在 Ubuntu 终端调用样例生成器，预期生成 100,000 行，脚本实际报告生成了 36 行。初始化和 Compose 配置校验已通过，因此先从生成器的行数参数排查。

**定位。** 生成器用 Bash 特殊变量 `LINES` 保存记录条数。终端中的 Bash 可在 `checkwinsize` 启用时更新 `LINES` 为终端高度。脚本在调用 awk 前运行外部命令，原先写入的 100000 可能被终端行数替换。[Bash 手册中的 checkwinsize](https://www.gnu.org/software/bash/manual/html_node/The-Shopt-Builtin.html)

**修复与复测。** 将业务变量改名为 `LOG_LINE_COUNT`，默认条数与 `--lines` 参数共同使用新变量。保留 36 行样例，另生成 `data/logs/access-100k.log`，用分析器确认总请求数为 100,000。修复已纳入 [提交 `8892e79`](https://github.com/wentao2112-lab/linux-group-assignment/commit/8892e79)，检查点见 [第 1 周 Issue #13](https://github.com/wentao2112-lab/linux-group-assignment/issues/13)。

```bash
bash scripts/gen-sample-logs.sh --lines 100000 --out data/logs/access-100k.log
wc -l data/logs/access-100k.log
./analyze.sh --log data/logs/access-100k.log --top 10 --out out/smoke-test
```

### 看板 JSON 接口返回 HTTP 404

**现象。** `./deploy.sh` 报告部署成功，`web` 和 `db` 都健康，`/healthz` 返回 `ok`，但 `/report/summary.json` 返回 HTTP 404。看板因此只能使用 CSV 退化数据。

**定位。** `analyze.sh` 在 `deploy.sh` 指定的临时目录生成了完整产物。`publish_reports` 只移交 `report.md` 和 `summary.csv`，随后清理临时目录。NGINX 将 `out/` 挂载为报告目录，故找不到生成过的 `summary.json`。

**现场处理与复测。** 将同一份日志在独立分析中生成的 JSON 复制到正式 `out/`。随后从 Windows 验证 `/healthz`、`/dashboard/`、`/report/summary.json` 均返回 HTTP 200。JSON 返回 100,000 次请求、15,974 个独立 IP、1,338 条 5xx，同时包含 10 个热门页面、7 种状态码和 24 个小时数据点。

```bash
install -m 0644 out/smoke-test/summary.json out/summary.json
curl -sS -o /dev/null -w "HTTP %{http_code}
" http://127.0.0.1:8080/report/summary.json
```

**修复后待现场复测。** 当前版本已将 `summary.json` 和 `report-snapshot.html` 纳入与 Markdown、CSV 相同的发布及失败恢复流程。用两份日志连续运行 `./deploy.sh`，确认 JSON 更新。再模拟一次分析失败，确认上次完整报告仍可用。联调记录见 [PR #11](https://github.com/wentao2112-lab/linux-group-assignment/pull/11) 和 [第 3 周 Issue #15](https://github.com/wentao2112-lab/linux-group-assignment/issues/15)。

## 六、测试与验收

2026 年 12 月 13 日，组内在 Ubuntu 22.04.5 LTS、Docker Engine 24.0.9、Compose v2.24.7 完成了集成复测。分析和部署均采用同一份模拟 NGINX 访问日志。

| 记录 | 实际命令或证据 | 结果与适用范围 |
| --- | --- | --- |
| 10 万行日志分析 | `./analyze.sh --log data/logs/access-100k.log --top 10 --out out/smoke-test` | **目标环境已实测**。100,000 次请求、15,974 个独立 IP、1,338 条 5xx，生成报告、CSV、JSON 和离线快照。 |
| M2 指标交叉校验 | [小样本证据](../../../tests/script-b/evidence/verify-sample.txt)、[另一组 10 万行证据](../../../tests/script-b/evidence/verify-100k.txt) | **模块已实测**。独立实现核对六类指标。不同样本的具体计数分别保留。 |
| 一键部署和健康 | `LOG_PATH=data/logs/access-100k.log ./deploy.sh`、`docker compose ps` | **目标环境已实测**。两服务 `healthy`，同一日志重新分析成功。当次使用构建缓存和已有容器，最终从零部署计时待验收。 |
| 看板完整数据 | 先验证 JSON 返回 404，再复制同批 JSON 并重测 HTTP | **目标环境已实测临时处理**。补入 JSON 后三个接口均为 200，一键发布待验收。 |
| 初始化、Makefile 和失败回滚 | [Script A 测试记录](../script-a/TEST_RESULTS.md) | **模块已实测**，环境为 Ubuntu 24.04 / Docker 29 的独立测试。正式项目的四个 Make 目标、幂等和失败回滚待验收。 |
| 巡检及定时执行 | [巡检分工 Issue #4](https://github.com/wentao2112-lab/linux-group-assignment/issues/4) | **待验收**。正常巡检、停机退出码和告警、恢复验证、cron 巡检及日报执行证据均需补齐。 |

| 周检查点 | 对应提交、PR 或证据 | 尚待验证 |
| --- | --- | --- |
| [第 1 周 · #13](https://github.com/wentao2112-lab/linux-group-assignment/issues/13) | 初始提交 `92075d0`、[初始化 PR #6](https://github.com/wentao2112-lab/linux-group-assignment/pull/6)、样例生成修复 `8892e79`。 | 目标环境干净初始化两次，检查 `.env` 校验和及缺少依赖的退出码。 |
| [第 2 周 · #14](https://github.com/wentao2112-lab/linux-group-assignment/issues/14) | [分析 PR #8](https://github.com/wentao2112-lab/linux-group-assignment/pull/8)、[容器 PR #7](https://github.com/wentao2112-lab/linux-group-assignment/pull/7)、小样本与 10 万行证据。 | 同一验收样本的三个指标独立核对、高去重回归、目标环境镜像体积和非 root 输出。 |
| [第 3 周 · #15](https://github.com/wentao2112-lab/linux-group-assignment/issues/15) | 集成提交 `7542c1e`、[集成 PR #11](https://github.com/wentao2112-lab/linux-group-assignment/pull/11)、Ubuntu 部署及 HTTP 记录。 | 自动发布完整报告、停机告警、cron、集成回滚和持久化。 |
| [第 4 周 · #12](https://github.com/wentao2112-lab/linux-group-assignment/issues/12) | [组长任务 #5](https://github.com/wentao2112-lab/linux-group-assignment/issues/5)、[文档 PR #16](https://github.com/wentao2112-lab/linux-group-assignment/pull/16) 和 [14 项验收清单](acceptance.md)。 | 从最终 `main` 干净克隆复测、记录全部 14 项、收齐分工表与录屏并排练演示。 |

## 七、分工与贡献

| 成员 | 负责模块 | 已有产出与后续验收 |
| --- | --- | --- |
| 石峰诚 | M1 初始化、M5 部署和 Makefile | 已合并 #6，包含脚本、接口与独立测试记录。完整产物发布和集成回滚待验收。 |
| 王佳琪 | M2 日志分析和看板数据 | #8 提供分析脚本、样例、核算和快照证据。高去重输入回归待验收。 |
| 杨溪源 | M3 镜像、M4 编排与容器验收 | #7 提供镜像、Compose、站点配置和容器实测文档。目标环境镜像体积、持久化及备份轮转待复验。 |
| 刘柏宏 | 样例日志、M5 巡检与 cron | 负责 #4 的日志与巡检交付。共用样例已可生成，正式巡检、停机告警和定时证据待验收。 |
| 朱文涛 | 组长、端到端联调、文档与演示 | 在 #11 汇总 Ubuntu 联调，在 #16 维护团队说明、验收清单和报告。最终 `main` 复测和演示待验收。 |

学号待组员确认后补入课程提交版分工表。互评结果在最终复验及演示排练后汇总。

## 八、不足与改进

1. **验证自动发布。** 在目标环境测试首次部署、换输入后二次部署、失败后保留上一版。看板以 HTTP 和实际指标同时核验。
2. **验证巡检和定时任务。** 安装 `conf/check.cron` 中的两条任务。记录一次由正常到停机、告警、恢复的完整过程，附退出码、`alert.log` 和 cron 执行时间。
3. **覆盖大样本边界。** 将高去重 URL 合成日志纳入回归，补齐过期日志清理、备份脚本恢复与卷持久化证据。保留正常样例和边界样例各自的核算结果。
4. **完成最终交付。** 从最终 `main` 干净克隆记录提交 SHA、环境版本、是否预载镜像、启动耗时、ShellCheck 和 14 项结果。确认离线演示环境后，按 8 分钟演示和 7 分钟问答排练并录屏。

验收结论以 [14 项验收清单](acceptance.md) 的最终记录为准。报告当前已具备设计与联调证据，以上待验收项目保留在对应 Issue 中。
