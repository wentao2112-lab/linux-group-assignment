# Script A — M1 / M5

正式个人成果：

- `init.sh`：创建运行目录并从 `.env.example` 生成本地 `.env`。
- `deploy.sh`：执行 Compose build、非破坏性 `up --no-recreate`、healthy 等待、分析及报告发布，并在失败时只回滚本次项目范围内新增或启动的容器。
- `Makefile`：提供 `build`、`up`、`check`、`report` 四个目标。

开始使用：

```bash
./init.sh
./deploy.sh
```

`.env` 仅作为本机配置，不提交真实密码或其他凭据。外部环境变量优先于 `.env` 默认值；配置文件按数据解析，不执行其中的 Shell 代码。

`tests/script-a/` 是与正式业务模块隔离的独立真实 Docker fixture，仅用于 Script A 验收，不代表其他成员的正式模块。当前回滚策略适用于同一 Compose 项目内无并发部署修改的场景；普通重复部署使用 `--no-recreate`，不会自动替换已有容器镜像版本。

## 容器与镜像模块（M3 / M4 / 选做①③）

根目录提供正式编排，与 `deploy.sh` 使用同一套 `.env` 与同一个 Compose 项目：

- `Dockerfile`：多阶段构建（`nginx:1.27-alpine`）、非 root（uid 101）、`EXPOSE 8080`、健康检查
- `compose.yml`：服务 `web` + `db`、网络 `logops_net`、卷 `logops_db_data`、四个只读挂载、日志上限
- `backup.sh`：全量备份 / 恢复（`--help`、参数校验、双层校验和、恢复后行数比对）
- `tests/`：一键验收、体积实测、备份演练、日志 7 天保留验证
- `docs/`：设计说明、接口约定、验收记录、答辩问答、使用手册

```bash
make sample-logs  # 生成 10 万行样例日志 → data/logs/access.log（部署前必须先有它）
make verify   # 容器模块一键验收（docs/验收记录-实测.md）
make size     # 实测镜像体积（docs/02-镜像体积对比.md）
make drill    # 备份恢复演练（docs/03-备份恢复演练记录.md）
```

实测：镜像 **73.8 MB**（优化前 284 MB，-74%），容器内 `whoami = nginx`，`down → up` 后数据不丢。
