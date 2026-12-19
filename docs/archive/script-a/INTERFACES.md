# Script A 正式接口与基准约定

以下为 Script A 当前可独立运行的接口。尚未取得团队确认的名称标记为 Script A 基准约定，不冒充团队最终约定。

## 正式配置模板

`.env.example` 至少包含：

`COMPOSE_PROJECT_NAME`、`COMPOSE_FILE`、`DEPLOY_SERVICES`、`HEALTH_SERVICES`、`ANALYZE_SCRIPT`、`CHECK_SCRIPT`、`LOG_PATH`、`TOP_N`、`REPORT_DIR`、`ACCESS_HOST`、`ACCESS_PORT`、`HEALTH_TIMEOUT_SECONDS`、`HEALTH_INTERVAL_SECONDS` 和需要随机生成的 `*_PASSWORD` 变量。

`init.sh` 读取同目录模板，创建 `data/logs`、`out`、`conf`，为 `*_PASSWORD` 生成本地随机值并写入 `.env`。真实 `.env` 不提交。

## deploy.sh

```text
./deploy.sh [--help]
```

执行 Compose build → `up -d --no-recreate` → 等待 `HEALTH_SERVICES` healthy →

```text
ANALYZE_SCRIPT --log LOG_PATH --top TOP_N --out <temporary-directory>
```

成功后发布 `REPORT_DIR/report.md` 和 `REPORT_DIR/summary.csv`。

`.env` 只作为默认配置；调用环境中的同名变量优先。配置值按数据解析，不 `source`、`eval` 或执行命令替换。

## Makefile

- `make build`：显式使用 `-f COMPOSE_FILE`，仅构建 `DEPLOY_SERVICES`。
- `make up`：显式使用 `-f COMPOSE_FILE`，执行 `up -d --no-recreate DEPLOY_SERVICES`。
- `make check`：调用 `CHECK_SCRIPT`，并传递项目名和 Compose 文件配置。
- `make report`：调用 `ANALYZE_SCRIPT --log --top --out`。

相对路径相对于 Makefile/脚本目录解析；绝对路径保持不变。

## 回滚边界

部署前后通过指定 Compose 项目的 `ps -aq` 追踪完整项目容器，因此覆盖 `depends_on` 自动启动的依赖。回滚只移除本次新增容器，或停止本次启动但部署前原本停止的容器；部署前运行中的容器不停止。状态读取失败时不猜测清理。不会删除卷、报告、日志或数据库数据，也不调用 `down -v` 或全局 Docker 清理。

## 独立 fixture 映射

`tests/script-a/` 使用 `compose.yaml`、服务 `web worker` 和自动依赖 `db`；端口变量为 `ACCESS_PORT`，日志为 `data/access.log`，`TOP_N=3` 仅为小型 fixture 测试值。它的 `P02_*` 变量只用于故障注入，不进入正式 `.env.example`。
