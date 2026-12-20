# LogOps 八分钟现场演示逐句稿

朱文涛主讲。六步用 6 分 15 秒，全程只切终端和浏览器。第六步复验完成后再打开 PPT，用 85 秒讲前三个取舍，最后留 20 秒。若老师要求全程不用 PPT，就在终端复述每步的加粗句。其后 7 分钟按《周检查与问答》分人应答。

## 提前十分钟检查环境，不占正式六步

在专用 Ubuntu 虚拟机中完成准备检查，先在另一份快照彩排。下面命令都用 Bash，默认配置，浏览器也在这台虚拟机上。检查输出，某一步失败就先停下来处理。脚本自己开启严格模式，交互终端不要开 set -e，否则预期的故障会退出会话。

```bash
cd ~
git --version
git ls-remote --exit-code --heads https://github.com/wentao2112-lab/linux-group-assignment.git integration/logops
docker version
docker compose version
docker info >/dev/null && echo 'Docker OK'
command -v bash git awk date sort uniq wc gzip curl make free timeout ss
df -h /; free -h
docker ps -a --format '{{.Names}}'
docker volume ls; docker network ls
ss -ltn 'sport = :8080'
test ! -e ~/logops-stage && echo '目标目录空闲'
docker image inspect nginx:1.27-alpine mariadb:11.4 --format '{{.RepoTags}}'
```

- 确认 8080 空闲，无 logops-web、logops-db、logops_net 或 logops_db_data 残留。已有实例就切换干净快照，避免停错服务或复用不匹配的密码。镜像可以留在快照里，容器、卷和演示目录不要预建。
- 联网准备默认流程可用 `docker pull nginx:1.27-alpine` 和 `docker pull mariadb:11.4`。提前从同版源码在独立准备机执行下列命令，生成断网备用镜像包。拷贝 dist/images 整个目录到演示机家目录。这一步需要真实 Docker，Git 仓库只包含源码、历史和固定样本。
```bash
git clone -b integration/logops --single-branch https://github.com/wentao2112-lab/linux-group-assignment.git ~/logops-build
cd ~/logops-build
./init.sh && make offline
bash scripts/prepare-offline.sh --check
```
- 若完全断网，在演示机执行 `sh ~/images/load.sh` 和 `docker image inspect logops-web:1.0 mariadb:11.4 --format '{{.RepoTags}}'`。第四步改用 `./deploy.sh --offline`。若老师要看构建，在同一台机器事先缓存基础镜像并试跑正常构建，保留普通部署入口。计时前返回 `cd ~`。
- 录屏从第一步开始，包含浏览器、故障、恢复、挂载与设计说明。可以用 `script -q -f ~/logops-session.txt` 另存终端记录，结束时 `exit`。终端记录无法替代录屏。避免显示口令、未经筛选的 inspect 或展开后的完整配置。

## ① 00:00–00:50　从克隆开始

```bash
git clone -b integration/logops --single-branch https://github.com/wentao2112-lab/linux-group-assignment.git ~/logops-stage
cd ~/logops-stage
git --no-pager log -7 --oneline
if command -v tree >/dev/null; then
  tree -a -L 2 -I '.git|.env|archive|evidence'
else
  find . -maxdepth 2 ! -path './.git*' | sort | sed -E 's,^[.]/([^/]+)/,    └─ ,;s,^[.]/,├─ ,'
fi
head -n 18 README.md
```

“老师好，我是组长朱文涛。我们直接从 GitHub 克隆 integration/logops 集成分支，从全新目录开始。这是大家的提交记录。根目录五个脚本是正式入口，tests 下同名文件只用于隔离实验。README 的三条命令完成初始化、部署和巡检。接下来我拆开演示，让每一步都有可以核对的结果。”

## ② 00:50–01:30　连跑两次初始化

```bash
./init.sh
sha256sum .env
./init.sh
sha256sum .env
docker compose config -q && echo '配置有效'
```

“第一次检查依赖、建目录并生成随机密码。第二次先验证已有配置，再输出‘已存在，跳过’。请看两次摘要相同。**初始化单独拆开，重复部署就不用重置数据库口令。** 我只显示摘要，不展示密码。”

## ③ 01:30–02:50　现场分析并手算

```bash
test ! -e data/logs/access.log && gzip -dc tests/fixtures/access.log.gz > data/logs/access.log
L=data/logs/access.log
./analyze.sh --log "$L" --top 10 --out out
head -n 25 out/report.md
head -n 9 out/summary.csv
wc -l < "$L"
awk '{print $1}' "$L" | sort -u | wc -l
awk '$9>=500 && $9<600 {n++} END{print n+0}' "$L"
```

“现在用仓库里的固定样本。请老师任选一个数字。这里我核对 5xx，第九列是响应码，只累计 500 到 599 的记录，得到 1,431。总数 100,000，第一列去重后是 15,971 个 IP。14 时的 9,288 次是七天同一小时合计。**分析只读输入文件，所以服务还没启动，也能先核对统计。**”

抽到其他指标，从下列命令任选一条。固定样本全部有效，手算按原始字段即可。换成混合异常行的日志时先统一有效行条件。

```bash
awk '{print $7}' "$L" | sort | uniq -c | sort -k1,1nr -k2,2 | head -10
awk '{print $9}' "$L" | sort | uniq -c
awk '$9~/^5/{print $9,$7}' "$L" | sort | uniq -c | sort -rn | head
cut -d: -f2 "$L" | sort | uniq -c | sort -rn | head
```

## ④ 02:50–04:15　部署并打开浏览器

```bash
./deploy.sh
docker compose ps
docker compose exec -T web whoami
P=$(awk -F= '$1=="ACCESS_PORT"{print $2}' .env)
B=http://127.0.0.1:$P
curl -fsS "$B/healthz"
curl -fsS "$B/report/summary.json" | cmp - out/summary.json && echo '线上与本地一致'
echo "$B/dashboard/"
```

断网仅有成品镜像时，把第一行换成 `./deploy.sh --offline`，如实说明跳过构建。等待 web、db 都为 healthy。**必须实际打开**终端最后打印的地址，默认 http://127.0.0.1:8080/dashboard/ 。指出请求数和高峰，刷新一次。若从宿主机浏览虚拟机，用可达的虚拟机 IP 代替 127.0.0.1。

“普通部署先构建、启动，再等待两项健康检查。**Web 只读托管静态文件，MariaDB 独立验证存储与恢复。页面不需要连数据库。** 容器内用户是 nginx。健康探针能访问页面，但 JSON 可能没发布，所以我还比较了线上和本地数据。现在请看浏览器，数值和刚才一致。”

## ⑤ 04:15–05:10　制造故障并恢复

```bash
./check.sh; echo "正常 rc=$?"
docker stop logops-web
./check.sh; rc=$?; echo "停服 rc=$rc"
tail -n 3 alert.log
docker compose up -d --no-build --pull never --wait
./check.sh; echo "恢复 rc=$?"
```

“只停止本次演示的 Web，数据库仍在。这里立即保存退出码，避免被 tail 覆盖。停服后返回 1，告警带时间，指出容器退出和端口不可达。**磁盘严格超过 80%、内存严格超过 90% 才触发资源告警。** 恢复后返回 0，历史告警依旧可查。”

## ⑥ 05:10–06:15　指出数据位置并验证重启

```bash
docker inspect -f '{{.Name}}{{range .Mounts}}{{println}}{{.Type}} {{.Source}} -> {{.Destination}} RW={{.RW}}{{end}}' logops-web logops-db
proof=$(mktemp)
sha256sum "$L" out/summary.csv out/summary.json out/report.md out/report-snapshot.html > "$proof"
docker compose restart web
docker compose up -d --no-build --pull never --wait
sha256sum -c "$proof"
curl -fsS "$B/report/summary.json" | cmp - out/summary.json && echo '重启后仍可读'
```

“请看 bind 的 Source，日志在宿主机 data/logs，报告在 out，Web 侧 RW=false。数据库的 volume 是 logops_db_data，目标是 /var/lib/mysql。现在只重启 Web，不重新跑分析。五个 OK 说明文件内容未变，HTTP 也能重新读到同一份 JSON。这里证明了文件持久化，数据库重建后的记录另有演练截图。”

## 六步结束后 06:15–07:40　设计讲解

- **第 1 页，10 秒**　“刚才从十万条请求算到一份可核验的报告。下面用三个设计选择解释，为什么能分别验证每一步。”
- **第 2 页，25 秒**　“脚本按运行时机分。初始化只建环境，每天更新报告只跑分析，五分钟巡检一次不用重建镜像。部署负责串联，先记录容器状态，再生成并检查四份文件。备份有独立入口，避免一次普通发布就触发恢复操作。”
- **第 3 页，25 秒**　“Web 和数据库的读写需求不同。Web 用非 root 用户读静态报告，只有它发布宿主端口。数据库需要可写卷，但没有对外发布端口。二者没有查询依赖，各自检查健康，部署脚本再等两边都就绪。”
- **第 4 页，25 秒**　“课程规定了两个严格大于的阈值。磁盘要给日志和备份留写入空间，所以更早提醒。内存会有短时波动，阈值更高。刚才故障触发的是容器和端口检查，和资源使用率无关。老师可以指定一个模块，我们直接打开源码。”
- 07:40–08:00 留给浏览器切换及延迟。第 5、6 页为提问备用。超时时留在终端讲完三处加粗内容，优先保住六步和设计取舍。
