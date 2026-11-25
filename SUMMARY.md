# P03 + P04 Script A 最终摘要

本轮合并完成 Script A 的 P03/P04 收尾：

- M1：`init.sh` 初始化、幂等提示和随机密码模板生成。
- M5：`deploy.sh` 的 Compose 部署、healthy 等待、分析和非破坏性回滚。
- 选做⑤：`Makefile` 的 `build`、`up`、`check`、`report`。
- 公共配置模板：`.env.example`。
- 独立真实 fixture：`tests/script-a/`，其中 `web` 通过 `depends_on` 自动启动 `db`，不代表其他成员正式模块。

## 本轮修复

- Makefile 显式传递 `-f COMPOSE_FILE`，并与 deploy.sh 使用一致的项目名、服务范围和相对/绝对路径规则。
- Makefile 的 build/up 只处理 `DEPLOY_SERVICES`，保留 check/report 业务接口并传播失败码。
- 外部环境变量优先于 `.env` 默认值；`.env` 只按 KEY=VALUE 解析，不执行 Shell 代码。
- 回滚状态改为追踪完整 Compose 项目范围，覆盖 `depends_on` 自动启动的容器。
- 报告发布恢复失败时保留备份和临时发布目录，不删除唯一有效备份。

## 最终实测

最终正常部署耗时为 **1.81 秒**，使用本机已有的 `nginx:latest` 基础镜像和本地构建的 `p03-script-a-fixture:local`。环境为 Ubuntu 24.04.3 LTS、Docker Client/Server 29.1.3、Docker Compose v2；未冒充 Ubuntu 22.04 / Docker 24 结果。

依赖新容器清理、原本停止依赖恢复、外部配置覆盖、非默认 Compose 文件和 Makefile 四目标均已真实执行。P02 未受影响的历史测试结果直接继承，未重复执行。

当前回滚策略适用于同一 Compose 项目无并发部署修改的场景。`--no-recreate` 不会在普通重复部署中自动替换已有容器镜像版本。
