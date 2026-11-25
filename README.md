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
