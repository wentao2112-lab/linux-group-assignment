# Script A 独立真实 fixture

此目录仅用于验收 Script A，不代表其他成员的正式业务模块。`web` 通过 `depends_on` 自动启动 `db`，用于验证依赖容器的状态追踪和失败回滚。

运行前执行 `./init.sh`。正常验收执行 `./deploy.sh`；Makefile 提供 `build`、`up`、`check`、`report`。`.env`、报告和运行时数据不提交。
