# 四周随抽随查与七分钟问答

在演示仓库根目录使用 Bash。每周第一条只读源码，可单独运行，不会改动环境。运行验证默认在本次的专用 Ubuntu 实例，先按[演示稿](demo.md)第 1 步克隆。想逐行讲，给源码命令追加 ` | less`，按 q 退出。

## 第 1 周　能跑起来　Issue #13

```bash
./scripts/week.sh 1
git log -1 --oneline 8892e79
git ls-files -s '*.sh' | head
tail -n 8 README.md
./init.sh && sha256sum .env
./init.sh && sha256sum .env
ls -ld conf data/logs out
test -e data/logs/access.log || gzip -dc tests/fixtures/access.log.gz > data/logs/access.log
wc -l data/logs/access.log
t=$(mktemp -d)
ln -s "$(command -v bash)" "$t/bash"
ln -s "$(command -v dirname)" "$t/dirname"
PATH="$t" bash init.sh; echo "缺 Docker rc=$?"
```

“看 init.sh 118–122 行。通过 validate_env 后就 exit 0，下面生成密码的流程不会执行。目录用 mkdir -p，Git 模式 100755 表示克隆后就可执行。最后一次只给子进程一个没有 Docker 的 PATH，预期提示缺少依赖，返回 1。” 空白演示机可另跑 `bash scripts/gen-sample-logs.sh --lines 100000 --out "$t/generated.log"` 检查生成器。不要用另一批数据覆盖固定样本。

## 第 2 周　算得准、镜像能访问　Issue #14

先完成第 1 周初始化与样本准备。下列临时容器由 Docker 自动分配本机端口，结束时仅停止这一只。若仅有断网成品镜像，省去 build，并说明使用已加载镜像。

```bash
./scripts/week.sh 2
L=data/logs/access.log
./analyze.sh --log "$L" --top 10 --out out
sed -n '1,25p' out/report.md
head out/summary.csv
awk '$9==502{n++}END{print n+0}' "$L"
grep '^status_502,' out/summary.csv
awk -F: '$2=="14"{n++}END{print n+0}' "$L"
grep '^hour_14,' out/summary.csv
awk '$7=="/course/linux/index.html"{n++} END{print n+0}' "$L"
docker compose build web
docker images logops-web
id2=$(docker run -d --rm -p 127.0.0.1::8080 logops-web:1.0)
addr=$(docker port "$id2" 8080/tcp)
curl --retry 5 --retry-connrefused -fsS "http://$addr/healthz"
docker exec "$id2" whoami
docker stop "$id2"
```

“请看第 7 列 URL 和第 9 列状态码。502 有 373 次，14 时有 9,288 次，首页 18,026 次。小时趋势补足 24 桶，空桶为零。Dockerfile 的构建阶段处理静态资源，运行阶段切到 nginx 用户，探针检查两个 URL。” 若抽到别的指标，见[演示稿第 3 步](demo.md)。可选 Python 仅用于独立测试。

```bash
bash tests/script-b/verify.sh
bash tests/test-analysis-edges.sh
python3 tests/script-b/verify_metrics.py "$L" out/summary.csv 10
```

## 第 3 周　编排、告警和定时任务　Issue #15

在本次演示目录完成前两周准备，然后执行。断网使用已导入镜像，首行部署改用 `./deploy.sh --offline`，第二行加 `--no-build --pull never`。

```bash
./scripts/week.sh 3
./deploy.sh
docker compose up -d --wait
docker compose ps
docker compose exec -T web /usr/local/bin/healthcheck.sh
./check.sh; echo $?
docker stop logops-web
./check.sh; echo $?
tail alert.log
docker compose up -d --no-build --pull never --wait
./check.sh; echo $?
sed "s|__LOGOPS_ROOT__|$PWD|g" conf/check.cron
crontab -l
```

“Compose 负责声明网络、卷和探针。deploy.sh 检查 running 与 healthy。check.sh 看资源、运行状态和 TCP，不重复做业务校验。停 Web 后返回码按 0、1、0 变化。模板每 5 分钟巡检，每天 00:05 重新分析，输出到 cron_run.log，告警追加到 alert.log。” sed 仅预览，crontab -l 才能看实际安装。安装时用 crontab -e 合并现有配置，不要覆盖已有任务。已安装时可查 `tail cron_run.log`。

## 第 4 周　验收和个人应答　Issue #12

```bash
./scripts/week.sh 4
git --no-pager log --oneline -12
git show --stat 8329a31
git show --stat ab76f50
cat docs/acceptance.md
bash tests/test-demo.sh
bash tests/test-report-publish.sh
```

“临时目录下用替身模拟容器接口，能重复检查真实的分析、发布和失败保护。实际容器运行以现场 ps、HTTP、返回码和重启校验为准。十二项技术证据之外，还有第十三项设计讲解和第十四项本人应答。”

在**另一台干净的演示虚拟机**用以下命令跑 12 项。脚本从当前分支再克隆一份，检测到同名资源会拒绝运行。会短暂停止新演示 Web，恢复后保留克隆目录和服务。可在 --demo 后加 --offline 使用成品镜像。命令行记录不能代替实际录屏。不要在六步中间再跑一遍。

```bash
set -o pipefail
bash tests/acceptance.sh --demo 2>&1 | tee "$HOME/logops-acceptance-$(date +%Y%m%d-%H%M%S).txt"
echo "验收 rc=$?"
```

## 7.3 随机提问

### 脚本与文本处理

- **为什么第二次没改密码？** init.sh 先验证现有文件，打印跳过就返回。空密码、占位密码和非法端口会被拒绝。不能用 source 直接执行配置，部署脚本按键值读取。
- **grep 没命中怎么办？** 无匹配为 1，命令出错通常为 2。严格模式下用 if 单独判断，不能把读取失败当成零。5xx 统计用 awk 的 END 输出 n+0，零次仍可出报告。
- **压缩日志要改哪儿？** 已支持 .gz。展示 `nl -ba analyze.sh | sed -n '98,125p'`。gzip -cd 只向标准输出写内容，管道失败返回 1。CRLF 和空白统一处理。空文件无高峰，并列取较早小时，全坏行拒绝发布。
- **为什么不直接 sort 后 head？** 在 pipefail 下，head 提前关闭会让上游收到 SIGPIPE。脚本用 awk 读完排序结果但只打印前 N 项。关联数组内存随不同 URL 数增长。

### 容器与镜像

- **为什么选这个镜像？** 已用 nginx:1.27-alpine。静态托管只需 NGINX 和 BusyBox。Alpine 的工具选项与 GNU 工具不同，容器探针写成 sh，复杂分析留在宿主 Bash。两版体积差还受基础系统和包集影响。
- **谁在运行？** Dockerfile 第 78 行 USER nginx，容器内执行 `docker compose exec -T web id`。非特权端口 8080、临时写入位置与只读报告权限要一起考虑。
- **探针为什么用 wget？** 镜像自带，先访问 /healthz 再访问 /dashboard/，各限时 1 秒。JSON 属于后续发布，单独用 curl 和 cmp 比对，避免先等报告才能生成报告的循环。
- **为何没有给数据库发布端口？** 备份通过 Compose exec 操作。db 在 logops_net 内有服务名，expose 3306 并不建立宿主端口映射。

### 编排与运维

- **depends_on 能保证就绪吗？** 短写只控制顺序。需要依赖时设置 condition 为 service_healthy 并配置可靠探针。当前 web 不查库，两者独立启动，部署完成前统一等待。
- **down 和 down -v 差在哪？** 前者移除项目容器和网络，默认保留命名卷。后者还会移除该项目声明的非外部卷。现场只停 Web，不能用删卷解决旧密码问题。
- **cron 为什么用绝对路径？** 计划任务工作目录与 PATH 不保证和登录时一致。模板明确 SHELL、PATH、项目目录和输出重定向。检查 crontab -l、systemctl status cron 和 cron_run.log。
- **为什么是 80 和 90？** 任务书给的边界。80% 与 90% 本身不告警，80% 对应磁盘，90% 对应内存。df 按整百分比读，free 在格式化前比较。端口可连接也不等于 JSON 正确。
- **如何看故障？** 用 `docker compose logs --tail 25 web`、`docker inspect -f '{{json .State.Health}}' logops-web`、`ss -ltn` 和 `df -h /` 依次定位。浏览器 403 先查 out 的遍历权限和文件读取权限。

### 协作与工程

- **组长具体解决了什么？** `git show --stat 8329a31` 展示四文件发布，`git show --stat 206bf57` 展示自定义端口修复，再打开 tests/acceptance.sh 说明从克隆到页面的计时。脚本 A 讲回滚，脚本 B 讲六类指标，容器负责人讲两类挂载，巡检负责人讲恢复和 cron。
- **为什么有一次 revert？** 先用 `git log --oneline --grep='^Revert'` 核对。没有命中就说没查到相应提交。部署失败回滚是恢复运行状态，Git revert 是新增反向提交，两者目的不同。
- **为什么数字跟旧截图不同？** 历史 Ubuntu 样本和固定包不是同一批输入。种子相同也可能因 awk 实现不同而变化。先看文件摘要，再用同一份输入核算，不能把旧样本的 IP 和当前样本的错误数拼在一起。
