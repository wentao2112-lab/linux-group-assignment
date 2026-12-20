# logops 课程验收清单

本清单对应课程设计第 8.1 节。当前证据来自 `integration/logops` 的 2026-12-13 Ubuntu 联调和各模块测试，证据基线为 [`8892e79`](https://github.com/wentao2112-lab/linux-group-assignment/commit/8892e79)。最终验收以从 `main` 干净克隆后在 Ubuntu 22.04、Docker 24、Compose v2 运行的结果为准。

**目标环境已实测**表示已有 Ubuntu 联调记录。**模块已实测**表示已有模块或独立测试环境的证据。**待验收**表示尚缺对应结果。每行末列留给最终 `main` 的复测记录。

## 14 项正式验收

| # | 验收项 | 当前状态与证据 | 最终 `main` 验收动作 |
| --- | --- | --- | --- |
| 01 | 仓库可克隆 | **目标环境已实测**。已从 GitHub 克隆并在 Ubuntu 联调。本次已补团队 README。 | **待验收**。从最终 `main` 克隆到新目录，按 [README](../../../README.md) 的三条命令启动。 |
| 02 | 初始化幂等 | **模块已实测**。Script A 测试记录覆盖初始化幂等。Ubuntu 联调确认已生成 `.env`。 | **待验收**。连续执行两次 `./init.sh`，确认第二次提示跳过且两次 `sha256sum .env` 一致。 |
| 03 | 缺少依赖有明确提示 | **待验收**。`init.sh` 已包含依赖检查，正式退出码证据待补。 | 在隔离测试环境模拟 Docker 命令不可用，验证明确提示以及退出码 `1`，关联 [#1](https://github.com/wentao2112-lab/linux-group-assignment/issues/1)。 |
| 04 | 分析参数与退出码 | **模块已实测**。`--help`、缺少日志参数、非法 `--top` 等见 [M2 小样本记录](../../../tests/script-b/evidence/verify-sample.txt)。 | **待验收**。运行 `./analyze.sh --help` 和不带参数的 `./analyze.sh`，分别核对退出码 `0`、`2`。 |
| 05 | 指标正确 | **目标环境已实测 + 模块交叉校验**。Ubuntu 样例得到 100,000 次请求、15,974 个独立 IP、1,338 条 5xx。[另一份 10 万行样例](../../../tests/script-b/evidence/verify-100k.txt)有独立校验。 | **待验收**。用同一份验收日志独立核对三项指标，并复测高去重 URL 回归，关联 [#2](https://github.com/wentao2112-lab/linux-group-assignment/issues/2)。 |
| 06 | 报表完整 | **目标环境已实测**。`report.md`、`summary.csv` 已生成。[样例报表](../../../tests/script-b/evidence/report-sample.md)涵盖六类指标。 | **待验收**。核对六类指标，并用 Excel 打开当次 `summary.csv`，检查列和编码。 |
| 07 | 镜像及服务可用 | **目标环境已实测**。构建了 `logops-web:1.0`，`/healthz` 和看板返回 HTTP 200。 | **待验收**。保存 `docker image ls logops-web` 和健康接口输出。课程镜像上限为 300 MB，组内优化目标为 100 MB。 |
| 08 | Web 以非 root 运行 | **模块已实测**。容器负责人在 Windows / Docker Desktop 29.7.2 的记录中验证 `whoami=nginx`。 | **待验收**。在目标环境运行 `docker compose exec -T web whoami`，保存结果。 |
| 09 | Compose 健康检查 | **目标环境已实测**。`docker compose config --quiet` 通过，`web` 和 `db` 均显示 `healthy`。 | **待验收**。从干净项目启动后，保存配置校验和 `docker compose ps` 输出。 |
| 10 | 数据持久化 | **模块已实测**。历史容器模块记录覆盖挂载和服务重建后数据保留。 | **待验收**。记录 `docker inspect` 的 Mounts，在目标环境重启服务，核对原有日志和报告仍在。 |
| 11 | 巡检告警 | **待验收**。已集成 `check.sh` 与 `conf/check.cron`，目标环境待复测。 | 运行一次正常巡检。停止 `web` 后确认 `check.sh` 退出 `1` 并写入 `alert.log`。恢复服务后再测。关联 [#4](https://github.com/wentao2112-lab/linux-group-assignment/issues/4)。 |
| 12 | 十分钟内一键部署 | **目标环境已实测核心流程**。12 月 13 日一键部署成功，当次使用已有镜像缓存和容器。 | **待验收**。从最终 `main` 的干净克隆准备样例，对 `./deploy.sh` 到网页可访问的过程计时，记录缓存条件和总耗时，目标不超过 10 分钟。 |
| 13 | 讲解清楚 | **待验收**。 | 排练时说明脚本划分、容器划分和巡检阈值三个设计取舍。 |
| 14 | 组员应答 | **待验收**。 | 逐人演练自己模块的原理、测试和异常处理。 |

## 证据与四次周检查

| 周检查点 | 主要证据与下次检查 |
| --- | --- |
| [第 1 周 · #13](https://github.com/wentao2112-lab/linux-group-assignment/issues/13) | [初始化 PR #6](https://github.com/wentao2112-lab/linux-group-assignment/pull/6)、[Script A 记录](../script-a/TEST_RESULTS.md)、[样例生成修复](https://github.com/wentao2112-lab/linux-group-assignment/commit/8892e79)。复测 `.env` 幂等和依赖退出码。 |
| [第 2 周 · #14](https://github.com/wentao2112-lab/linux-group-assignment/issues/14) | [分析 PR #8](https://github.com/wentao2112-lab/linux-group-assignment/pull/8)、[编排 PR #7](https://github.com/wentao2112-lab/linux-group-assignment/pull/7)、[容器模块记录](../../验收记录-实测.md)。补齐高去重日志和目标环境的非 root 验证。 |
| [第 3 周 · #15](https://github.com/wentao2112-lab/linux-group-assignment/issues/15) | [集成草稿 PR #11](https://github.com/wentao2112-lab/linux-group-assignment/pull/11)。12 月 13 日看板的 JSON 接口先返回 404，手动复制同批数据的 JSON 后返回 200。待验证部署自动发布 JSON 与离线快照、失败时保留上次报告、停机告警及 cron 运行。 |
| [第 4 周 · #12](https://github.com/wentao2112-lab/linux-group-assignment/issues/12) | [组长验收任务 #5](https://github.com/wentao2112-lab/linux-group-assignment/issues/5)。收齐最终 `main` 的 14 项结果、设计报告、分工和现场演示记录。 |

## 交付补充检查

- [ ] 检查 ShellCheck、运行入口的执行位及 `.gitignore`，将 `.env`、真实凭据、运行日志和报告留在本机。
- [ ] 目标环境复验日志 7 天轮转、[数据库备份恢复](../../03-备份恢复演练记录.md)、完整看板和 `make build`、`make up`、`make check`、`make report` 四个目标。
- [ ] 补齐分工表的学号、八节设计报告与录屏，验证预载镜像后的离线演示。按 8 分钟演示、7 分钟问答排练。

最终复测时记录实际日期、提交 SHA、环境版本、测试命令、结果与截图或 Issue 链接。
