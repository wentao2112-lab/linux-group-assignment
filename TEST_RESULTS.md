# P03 + P04 Script A 测试结果

## 本轮环境

| 项目 | 实际值 |
|---|---|
| OS | Ubuntu 24.04.3 LTS |
| Docker Client / Server | 29.1.3 / 29.1.3 |
| Fixture project | `p03-script-a` |
| HTTP | `http://127.0.0.1:18082` |
| 基础镜像 | 本机已有 `nginx:latest` |
| fixture 镜像 | 本地构建 `p03-script-a-fixture:local` |
| 最终成功部署耗时 | 1.81 秒 |

## 受影响功能验收

- Bash 语法、ShellCheck：通过，无告警。
- `init.sh` 与 `.env.example`：生成配置成功；Compose config 检查通过。
- 正常部署：`web`、`worker`、自动依赖 `db` 均为 healthy；HTTP、报告生成通过。
- Makefile 使用非默认 `compose.alt.yaml` 实际执行 `build`、`up`、`check`、`report`，四目标通过；build/up 只使用 `DEPLOY_SERVICES=web worker`，db 由 Compose `depends_on` 自动启动。
- 外部配置优先级：外部 `COMPOSE_PROJECT_NAME` 和 `P02_BUILD_FAIL=1` 覆盖 `.env`，构建按外部值失败，返回码 1，override 项目没有留下容器。
- 新容器回滚：独立项目中分析失败后，自动启动的 db、web、worker 全部清理；既有 `p03-script-a` 项目仍 healthy，报告保持不变。
- 停止依赖恢复：web 预先运行、db/worker 预先停止；健康超时后 web 仍运行，db/worker 恢复停止，报告保留。
- 最终正常部署：成功，最终耗时 1.81 秒；`make check` 和 HTTP health 通过。

真实终端输出保存在 `tests/script-a/evidence/`，包括外部变量失败、依赖分析失败、依赖健康超时、最终容器状态、HTTP、报告和耗时。

## 继承的 P02 结果

P02 已通过的 init 幂等、重复部署、构建失败、基础健康回滚、分析失败、报告/持久化保护等未受本轮修改影响的结果直接继承；未重复执行。P02 历史完整部署耗时为 7.21 秒，本轮最终修复后的独立依赖 fixture 部署耗时为 1.81 秒。

## 测试环境限制

测试使用本机已有 `nginx:latest`，未虚构冷启动下载；未声称完成课程指定 Ubuntu 22.04 / Docker 24 验收。一次独立测试项目初始复用 18082 端口导致启动失败，Script A 正确回滚；随后改用 18083 完成依赖分析失败测试。无关容器、镜像标签、数据卷和既有实验文件未被清理。
