# LogOps · 课程网站访问日志分析

## 三条命令

```bash
./init.sh
./deploy.sh --sample
./check.sh
```

在 Ubuntu 22.04、Docker 24、Compose v2.24.7 环境执行。另需 Git、Bash、GNU 常用工具、gzip、curl、free 和 Make。浏览器打开 http://127.0.0.1:8080/dashboard/ 。默认对外地址由 .env 的 ACCESS_HOST、ACCESS_PORT 设置。

**现场六步**请按[计时讲稿](docs/demo.md)从 GitHub 克隆 `integration/logops` 分支。上面三条用于快速启动，`--sample` 仅在缺少默认输入时生成新样本。要复现报告数字，在初始化后解压仓库自带的固定十万行样本并执行分析，之后使用 `./deploy.sh`。已有真实日志时请换干净目录。

```bash
test ! -e data/logs/access.log && gzip -dc tests/fixtures/access.log.gz > data/logs/access.log
./analyze.sh --log data/logs/access.log --top 10 --out out
./deploy.sh
```

交付代码统一位于 GitHub 仓库 `integration/logops` 分支（`main` 仅保留早期模块）。预载两张成品镜像而无构建条件时将部署命令换成 `./deploy.sh --offline`。它禁止构建和拉取，仍等待两个服务健康并实际生成报告。演练前核对镜像与源码版本。

## 环境与数据

不要在多套实例间混用固定容器名、网络和数据库卷。旧卷已按原密码初始化，重复使用时须保留配套 .env。原实例与新克隆请分开使用虚拟机。日常一键演示也可用 `make demo`。

- **演示数据**　`--sample` 仅在默认的 `data/logs/access.log` 不存在时生成 10 万行样例。已有文件即使为空也会保留。也可提前运行 `make sample-logs` 单独准备样例。
- **真实数据**　先把访问日志放到 `.env` 的 `LOG_PATH`，再执行 `./deploy.sh`。容器把自身访问记录写到标准输出，浏览看板不会改写输入日志。
- **配置**　首次初始化生成随机数据库密码。再次执行会校验并保留 `.env`，请勿提交本机配置。修改端口等配置后，普通部署的 `--no-recreate` 不会重建已有容器。需要应用新端口时可执行 `docker compose up -d web`，期间 Web 服务会短暂重启。
- **报告**　默认在 `out/` 发布 `report.md`、`summary.csv`、`summary.json` 和 `report-snapshot.html`。部署失败时只回滚本次新增或启动的容器。请勿并发部署同一项目。

## 项目导航

| 位置 | 用途 |
| --- | --- |
| 根目录 | `init.sh` 初始化、`deploy.sh` 部署、`analyze.sh` 分析、`check.sh` 巡检、`backup.sh` 备份恢复 |
| `Dockerfile`、`compose.yml`、`docker/` | 正式镜像、服务编排与健康检查。`Dockerfile.legacy` 只用于 `make size` 体积对比 |
| `conf/`、`dashboard/` | NGINX 配置、cron、日志轮转与看板前端 |
| `scripts/`、`data/logs/`、`out/` | 辅助脚本、输入日志、输出报告 |
| `tests/` | [部署隔离测试](tests/script-a/README.md)、[分析测试](tests/script-b/README.md)和容器验收。子目录的同名脚本仅用于测试 |
| `docs/` | [14 项验收清单](docs/acceptance.md) · [设计报告](docs/design-report.md) · [历史容器记录](docs/11-集成验收记录.md) · [脚本 A 历史交付](docs/archive/script-a/) |

## 现场验收

1. 连跑两次 `./init.sh`，用 `sha256sum .env` 比较两次结果。使用 `docker compose config -q` 检查配置。
2. 演示环境先运行 `make sample-logs`，再运行 `./analyze.sh --log data/logs/access.log --top 10 --out out`。用 `wc -l data/logs/access.log` 核对样例总数。
3. 运行 `./deploy.sh` 和 `docker compose ps`，检查 web、db 均为 healthy。用 `docker compose exec web whoami` 核对非 root 身份。
4. 仅在演示环境执行 `docker compose stop web`，再执行 `./check.sh`。紧接着运行 `echo $?` 应得到 1，用 `tail alert.log` 查看告警。执行 `./deploy.sh` 恢复后再次巡检，正常返回 0。
5. 用 `docker inspect logops-web --format '{{json .Mounts}}'` 查看挂载。原始输入和报告保存在宿主机，数据库使用命名卷。

## 定时任务

将 `conf/check.cron` 中的 `__LOGOPS_ROOT__` 替换为仓库绝对路径，通过 `crontab -e` 将模板内容添加到有 Docker 权限的用户计划中，保留原有任务。用 `crontab -l` 确认。每 5 分钟巡检一次，每天 00:05 通过 `make report` 重新分析当前日志。运行输出写入根目录的 `cron_run.log`，异常另记入 `alert.log`。

根磁盘使用率超过 80%、内存使用率超过 90%、项目服务缺失或未运行、Web 端口无法连接时，巡检会告警。用 `./check.sh --help` 查看用法，参数错误返回 2。

### 容器日志按日归档（Web / DB，保留 7 天）

- **来源**　`logops-web`（nginx access/error → 标准输出/标准错误）与 `logops-db`（MariaDB 错误日志 → 标准错误），由 compose 的 `json-file` 驱动保存。容量限制保持原样（`max-size=10m`、`max-file=3`），本脚本只读，不改写 Docker 管理的日志文件。
- **归档**　`scripts/archive-container-logs.sh` 用 `docker logs --timestamps --since/--until` 按自然日导出到 `data/logs/archive/web/web-YYYYMMDD.log` 与 `data/logs/archive/db/db-YYYYMMDD.log`。默认导出昨天；同日重跑覆盖同一个文件，不堆积。
- **保留**　最近 7 个自然日（含当天）：`today-6 … today`。按日期判断，早于 `today-6` 的归档被删；缺一天不会让窗口后移；只匹配 `<服务>-<YYYYMMDD>.log(.gz)`，`out/`、样例日志等无关文件不动。
- **安装**　`bash scripts/install-container-log-archive.sh` 写入当前用户 crontab（需要该用户能执行 docker），每天 `00:10` 执行（在 `00:05` 日报生成之后）。重复安装只会保留一个任务块。时区按系统时区，建议先 `timedatectl` 确认是 `Asia/Shanghai`。
- **位置**　归档任务输出 `data/logs/container-archive.log`；归档文件在 `data/logs/archive/`。
- **检查**　`bash scripts/install-container-log-archive.sh --show`、`crontab -l`、`make archive-logs`、`make verify-archive`。
- **停用**　`bash scripts/install-container-log-archive.sh --uninstall`。
- **隔离缩短周期验证**　`bash scripts/install-container-log-archive.sh --cron-expr '* * * * *'`；验证完再执行不带参数的安装命令恢复 `10 0 * * *`。

## 单独验证

在仓库根目录按需执行。前两项可在无 Docker 的环境测试分析功能，第二项需要 Python 3。

```bash
bash tests/script-b/verify.sh          # 40 项小样本检查
bash tests/script-b/run_big_check.sh   # 10 万行独立交叉核算
make report                           # 使用已配置的日志重新生成报告
make health                           # 查看两个容器的健康状态
make verify-archive                   # 容器日志按日归档的 7 天边界（临时目录，不需要 Docker）
make archive-logs                     # 归档 web/db 容器日志并清理过期归档（需要 Docker）
```

容器验收、体积对比、备份恢复演练分别使用 `make verify`、`make size`、`make drill`，涉及服务变更或数据恢复的操作请在独立测试环境执行。历史实测结果和各周检查记录见[验收清单](docs/acceptance.md)。

## 组长交付与抽查

[48 页课程设计报告](docs/submission/LogOps课程设计报告.docx) · [22 张 SVG 图源](docs/submission/figures/) · [设计讲解及演讲者备注](docs/submission/LogOps设计讲解.pptx) · [固定样本](tests/fixtures/access.log.gz)

- [六步命令与讲稿](docs/demo.md) · [四周源码、复验命令和 7.3 问答](docs/weeks.md) · [验收证据](docs/acceptance.md)
- [组长交接、风险和互评](docs/leader.md) · [八节设计说明](docs/design-report.md)。docs 下编号 00–11 的文档及早期 Word 手册保留模块阶段的原始记录。
- 不启动容器即可执行 `./scripts/week.sh 1` 至 `./scripts/week.sh 4`。只在独立干净的 Ubuntu 演示机上运行 `bash tests/acceptance.sh --demo`，其中包含暂停和恢复新 Web 实例的实测。

## 分工

| 姓名 | 学号 | 班级 | 角色与负责模块 | 任务 |
| --- | --- | --- | --- | --- |
| 朱文涛 | 202421120086 | 信管2402 | 组长，架构、跨模块联调、验收、文档和演示 | [#5](https://github.com/wentao2112-lab/linux-group-assignment/issues/5) |
| 石峰诚 | 202421130068 | 计科（卓越2401） | 脚本 A，M1 初始化、M5 部署回滚、Makefile | [#1](https://github.com/wentao2112-lab/linux-group-assignment/issues/1) |
| 王佳琪 | 202421090383 | 统计2401 | 脚本 B，M2 日志分析、报表与看板数据 | [#2](https://github.com/wentao2112-lab/linux-group-assignment/issues/2) |
| 杨溪源 | 202421130070 | 信管2402 | 容器，M3 镜像、M4 编排、备份恢复 | [#3](https://github.com/wentao2112-lab/linux-group-assignment/issues/3) |
| 刘柏宏 | 202421130165 | 信管2402 | 数据与巡检，样例日志、M5 巡检、cron 与轮转 | [#4](https://github.com/wentao2112-lab/linux-group-assignment/issues/4) |
