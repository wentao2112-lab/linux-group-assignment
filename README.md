# logops 日志分析与部署

《Unix与Linux系统》课程设计。使用 Bash 分析 Nginx 访问日志，生成 Markdown、CSV 和看板数据，再通过 Docker Compose 启动 NGINX 和 MariaDB。

输入日志 → `analyze.sh` → `out/` 报告 → NGINX `/report/` 和 `/dashboard/`。

## 环境与启动

验收环境为 Ubuntu 22.04、Docker 24、Docker Compose v2。需要 Bash、awk、GNU 基础工具、Git、Make 和 curl，当前用户需要能访问 Docker。ShellCheck 用于脚本检查。首次构建前准备好基础镜像。现场离线演示时提前把镜像准备到演示机。

联调期间从 `integration/logops` 克隆。最终课程验收时从合并后的 `main` 干净克隆。

```bash
git clone --branch integration/logops https://github.com/wentao2112-lab/linux-group-assignment.git logops
cd logops
```

在项目根目录依次执行下面三条命令。

```bash
./init.sh
make sample-logs
./deploy.sh
```

`init.sh` 根据 `.env.example` 创建 `.env`，后续运行保留已有配置。`make sample-logs` 默认生成 10 万行到 `data/logs/access.log`，保留已有非空文件。`deploy.sh` 构建镜像、启动服务、等候健康检查并生成报告。请将 `.env` 和运行数据留在本机。

如果需要使用另一份样例文件，部署时可传入 `LOG_PATH=data/logs/access-100k.log ./deploy.sh`。站点默认从 Ubuntu 浏览器访问 `http://127.0.0.1:8080/dashboard/`。`.env` 中的 `ACCESS_PORT` 控制发布端口，`ACCESS_HOST=0.0.0.0` 表示监听所有本地接口。

```bash
docker compose config --quiet
docker compose ps
curl -fsS http://127.0.0.1:8080/healthz
```

## 文件与常用操作

| 入口或目录 | 用途 |
| --- | --- |
| `init.sh`、`.env.example` | 检查依赖、创建目录、生成本地配置 |
| `analyze.sh`、`scripts/gen-sample-logs.sh` | 分析访问日志、离线生成样例 |
| `deploy.sh`、`Makefile` | 部署入口和 `build`、`up`、`check`、`report` 等命令 |
| `Dockerfile`、`compose.yml`、`conf/` | NGINX 镜像、`web` 与 `db` 编排、配置及挂载 |
| `dashboard/`、`data/logs/`、`out/` | 看板页面、输入日志、生成报告 |
| `backup.sh`、`tests/`、`docs/` | 备份恢复、模块测试及验收资料 |

单独分析时可以执行下面两条命令。

```bash
./analyze.sh --log data/logs/access.log --top 10 --out out/smoke-test
ls -lh out/smoke-test/
```

## 验收与四次周检查

12 月 13 日 Ubuntu 联调已完成 10 万行日志分析和一键部署，`web`、`db` 均为 `healthy`。部署当前发布 Markdown 与 CSV，JSON 接口曾返回 404，手动补上同批 JSON 后返回 200。自动发布 JSON 和离线快照、正式 `check.sh`、cron 及最终 `main` 的全量复测仍待完成。`make check` 的集成验收依赖根目录 `check.sh`。见 [集成草稿 PR #11](https://github.com/wentao2112-lab/linux-group-assignment/pull/11)。

按 [14 项验收清单](docs/acceptance.md) 逐项记录。演示顺序为查看仓库 → 两次初始化 → 独立分析 → 部署和页面 → 停机告警 → 检查 Mounts 和持久化。告警环节在正式巡检脚本和 cron 验证通过后排练，停机测试结束后恢复 `web`。

| 检查点 | GitHub 记录 |
| --- | --- |
| 第 1 周 · 仓库与初始化 | [里程碑 1](https://github.com/wentao2112-lab/linux-group-assignment/milestone/1) · [检查 Issue #13](https://github.com/wentao2112-lab/linux-group-assignment/issues/13) |
| 第 2 周 · 分析与镜像 | [里程碑 2](https://github.com/wentao2112-lab/linux-group-assignment/milestone/2) · [检查 Issue #14](https://github.com/wentao2112-lab/linux-group-assignment/issues/14) |
| 第 3 周 · 一键部署与巡检 | [里程碑 3](https://github.com/wentao2112-lab/linux-group-assignment/milestone/3) · [检查 Issue #15](https://github.com/wentao2112-lab/linux-group-assignment/issues/15) |
| 第 4 周 · 正式验收与演示 | [里程碑 4](https://github.com/wentao2112-lab/linux-group-assignment/milestone/4) · [检查 Issue #12](https://github.com/wentao2112-lab/linux-group-assignment/issues/12) |

## 分工

| 成员 | 角色与交付 | 任务 |
| --- | --- | --- |
| 石峰诚 · `stonfengcheng-source` | 初始化、一键部署、回滚 | [#1](https://github.com/wentao2112-lab/linux-group-assignment/issues/1) |
| 王佳琪 · `baifantuan` | 日志指标、报告及看板数据 | [#2](https://github.com/wentao2112-lab/linux-group-assignment/issues/2) |
| 杨溪源 · `GH-yxy` | 镜像、编排、容器验收及备份恢复 | [#3](https://github.com/wentao2112-lab/linux-group-assignment/issues/3) |
| 刘柏宏 · `LBH-bot` | 样例日志、巡检、cron 与轮转 | [#4](https://github.com/wentao2112-lab/linux-group-assignment/issues/4) |
| 朱文涛 · `wentao2112-lab` | 组长、集成复测、交付文档和演示 | [#5](https://github.com/wentao2112-lab/linux-group-assignment/issues/5) |

学号由组员确认后补入课程提交版分工表。
