# 最终验收截图操作说明

截图前进入准确目录：

```bash
cd /home/sfc/projects/unix-final/linux-group-assignment/tests/script-a
```

当前独立环境已保持 `p03-script-a` 的 web、worker、db healthy。不要在截图前执行清理命令，不要显示 `.env` 内容。

## 图 1：init.sh 初始化与目录

使用隔离临时副本，避免改变最终运行环境：

```bash
shot=/tmp/script-a-init-shot
rm -rf "$shot"
cp -a /home/sfc/projects/unix-final/linux-group-assignment/tests/script-a/. "$shot/"
rm -f "$shot/.env"
(cd "$shot" && ./init.sh && find data out conf -maxdepth 1 -type d -print && stat -c '%a %n' .env)
```

预期：初始化完成，目录存在，`.env` 权限为 600。

## 图 2：重复初始化

```bash
./init.sh
stat -c '%a %n' .env
```

预期：输出 `.env 已存在，跳过`，权限保持 600。

## 图 3：帮助、非法参数与退出码

```bash
./init.sh --help
set +e; ./init.sh --invalid; rc=$?; set -e; printf 'invalid_rc=%s\n' "$rc"
```

预期：帮助信息完整，非法参数返回非零。

## 图 4：最终成功部署和耗时

```bash
./deploy.sh
cat evidence/final-deployment-duration.txt
```

预期：输出 `部署成功`、访问地址和 `final_deployment_elapsed_seconds=1.81` 附近的实测值。

## 图 5：容器 healthy

```bash
docker compose --project-name p03-script-a --project-directory "$PWD" -f compose.yaml ps
```

预期：web、worker、db 均为 `Up ... (healthy)`。

## 图 6：HTTP 实际访问

```bash
curl --fail http://127.0.0.1:18082/
curl --fail http://127.0.0.1:18082/healthz
```

预期：分别看到 `LogOps P02 fixture` 和 `healthy`。

## 图 7：报告和 CSV

```bash
sed -n '1,80p' reports/report.md
cat reports/summary.csv
```

预期：报告存在，CSV 包含 `total_records` 和 `top_n`。

## 图 8：依赖失败回滚与数据保护证据

```bash
sed -n '1,120p' evidence/dependency-analysis-failure.txt
sed -n '1,120p' evidence/dependency-health-timeout.txt
sed -n '1,80p' evidence/final-compose-ps.txt
```

预期：失败日志包含回滚完成；最终状态显示既有项目 healthy，报告仍存在。

## 图 9：Makefile 四目标和非默认 Compose 文件

```bash
COMPOSE_FILE=compose.alt.yaml make build
COMPOSE_FILE=compose.alt.yaml make up
COMPOSE_FILE=compose.alt.yaml make check
make report
```

预期：四个目标均成功，build/up 命令中显示 `-f .../compose.alt.yaml`。

## 图 10：ShellCheck

```bash
cd /home/sfc/projects/unix-final/linux-group-assignment
shellcheck init.sh deploy.sh tests/script-a/check.sh
```

预期：无告警输出。

## 图 11：GitHub 正式交付

打开 `GIT_DELIVERY.md` 中记录的 PR URL，截图应包含 PR 标题、`feature/script-a -> main`、测试摘要和 `Refs #1`。PR 创建不等于合并，禁止截图表述为已合并。
