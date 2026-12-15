# LogOps · 课程网站访问日志分析

## 首次运行

在 Ubuntu 22.04 上准备 Bash、awk、GNU Make、Docker 和 Compose v2，确认当前用户能执行 `docker info`。在仓库根目录运行以下三条命令。

```bash
./init.sh
./deploy.sh --sample
./check.sh
```

打开 [本机看板](http://127.0.0.1:8080/dashboard/)。若修改了 `ACCESS_PORT`，请使用部署结束时打印的地址。看板优先读取 `summary.json`，CSV 仅提供基础指标。

- **演示数据**　`--sample` 仅在默认的 `data/logs/access.log` 不存在时生成 10 万行样例。已有文件即使为空也会保留。也可提前运行 `make sample-logs` 单独准备样例。
- **真实数据**　先把访问日志放到 `.env` 的 `LOG_PATH`，再执行 `./deploy.sh`。容器把自身访问记录写到标准输出，浏览看板不会改写输入日志。
- **配置**　首次初始化生成随机数据库密码。再次执行会校验并保留 `.env`，请勿提交本机配置。修改端口等配置后，普通部署的 `--no-recreate` 不会重建已有容器。需要应用新端口时可执行 `docker compose up -d web`，期间 Web 服务会短暂重启。
- **报告**　默认在 `out/` 发布 `report.md`、`summary.csv`、`summary.json` 和 `report-snapshot.html`。部署失败时只回滚本次新增或启动的容器。请勿并发部署同一项目。

## 现场验收

1. 连跑两次 `./init.sh`，用 `sha256sum .env` 比较两次结果。使用 `docker compose config -q` 检查配置。
2. 演示环境先运行 `make sample-logs`，再运行 `./analyze.sh --log data/logs/access.log --top 10 --out out`。用 `wc -l data/logs/access.log` 核对样例总数。
3. 运行 `./deploy.sh` 和 `docker compose ps`，检查 web、db 均为 healthy。用 `docker compose exec web whoami` 核对非 root 身份。
4. 仅在演示环境执行 `docker compose stop web`，再执行 `./check.sh`。紧接着运行 `echo $?` 应得到 1，用 `tail alert.log` 查看告警。执行 `./deploy.sh` 恢复后再次巡检，正常返回 0。
5. 用 `docker inspect logops-web --format '{{json .Mounts}}'` 查看挂载。原始输入和报告保存在宿主机，数据库使用命名卷。

## 定时任务

将 `conf/check.cron` 中的 `__LOGOPS_ROOT__` 替换为仓库绝对路径，通过 `crontab -e` 将模板内容添加到有 Docker 权限的用户计划中，保留原有任务。用 `crontab -l` 确认。每 5 分钟巡检一次，每天 00:05 通过 `make report` 重新分析当前日志。运行输出写入根目录的 `cron_run.log`，异常另记入 `alert.log`。

根磁盘使用率超过 80%、内存使用率超过 90%、项目服务缺失或未运行、Web 端口无法连接时，巡检会告警。用 `./check.sh --help` 查看用法，参数错误返回 2。

## 容器与镜像模块（M3 / M4 / 选做①③）

根目录提供正式编排，与 `deploy.sh` 使用同一套 `.env` 与同一个 Compose 项目：

- `Dockerfile`：多阶段构建（`nginx:1.27-alpine`）、非 root（uid 101）、`EXPOSE 8080`、健康检查
- `compose.yml`：服务 `web` + `db`、网络 `logops_net`、卷 `logops_db_data`、四个只读挂载、日志上限
- `backup.sh`：全量备份 / 恢复（`--help`、参数校验、双层校验和、恢复后行数比对）
- `tests/`：一键验收、体积实测、备份演练、日志 7 天保留验证
- `docs/`：设计说明、接口约定、验收记录、答辩问答、使用手册

```bash
make verify   # 容器模块一键验收（docs/验收记录-实测.md）
make size     # 实测镜像体积（docs/02-镜像体积对比.md）
make drill    # 备份恢复演练（docs/03-备份恢复演练记录.md）
```

容器模块原验收记录：镜像 **73.8 MB**（优化前 284 MB，-74%），容器内 `whoami = nginx`，`down → up` 后数据不丢。

## 模块分工

| 角色 | 负责模块 |
| --- | --- |
| 脚本开发 A | 初始化与部署 |
| 脚本开发 B | 日志分析与看板 |
| 容器与镜像 | 镜像构建、服务编排与备份恢复 |
| 数据与巡检 | 日志准备、巡检和定时任务 |
| 组长、测试与文档 | 集成验收、报告与演示 |

`tests/script-a/` 是独立的部署测试环境，使用自己的服务和配置。正式演示请在仓库根目录运行。
