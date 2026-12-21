# LogOps 集成设计说明

[完整课程报告](submission/LogOps课程设计报告.docx)共 48 页。系统设计见第 7 至 29 页，问题与修复见第 30 至 33 页，测试与验收见第 34 至 45 页，分工和后续工作见第 46 至 48 页。下载仓库后打开 [图册](submission/figures/图册.html) 可按报告图号查找 22 张 SVG。原 Ubuntu 截图和本轮固定输入分别标注。

## 一、需求与范围
课程网站从一份指定的 NGINX 日志生成可人工复算的周期报告。范围为单机、离线文件、静态看板。独立 IP 不代表人数，日报任务不会自动截取前一天。

## 二、总体设计
宿主机 Bash 分析 data/logs/access.log，在 out 生成 report.md、summary.csv、summary.json、report-snapshot.html。Compose 的 Web 容器只读挂载输入、输出、配置和看板，浏览器优先读取 JSON，失败时用 CSV 补充基本指标。MariaDB 仅承担持久化和恢复实验。

## 三、脚本设计
init.sh 校验依赖与 .env，仅首次写入随机口令。analyze.sh --log 文件 [--top N] [--out 目录] 统一解压、清洗、统计和输出。有效行至少九列，时间字段及状态码可解析。deploy.sh 记录旧状态，构建和启动容器，等待健康，检查并发布四份文件。--sample 仅在缺少默认输入时造数据，--offline 使用成品镜像。check.sh 检查根磁盘、内存、运行状态与 TCP。backup.sh 可按 all、db、files 选择备份范围，用 --list 和 --verify 只读核对。

## 四、容器与编排
项目名 linux-group-assignment，端口由 ACCESS_PORT 给出。nginx:1.27-alpine 两阶段构建，USER nginx。探针请求 /healthz 和 /dashboard/。db 采用 mariadb:11.4，检查连接及 InnoDB，使用 logops_db_data。两个服务接入 logops_net，只有 Web 发布端口。服务独立，部署脚本等待两项就绪。普通重复部署使用 --no-recreate。

## 五、关键问题与解决
样本只有 36 行的问题源于 LINES 与终端变量重名，改用 LOG_LINE_COUNT。JSON 曾因发布时只复制两份文件而返回 404，现用四文件清单并检查非空。当前版还统一了异常短行、空高峰和排名并列规则。[组长记录](leader.md)列出提交依据。

## 六、测试与验收
[十四项清单](acceptance.md)区分本版复算、原 Ubuntu 截图及待现场复验。演示统一使用固定十万行样本，独立 IP 15971，5xx 1431，高峰 14 时 9288 次。

## 七、分工与贡献
人员和学号见 [README](../README.md)。组长负责整体验收和接口一致性，实际工时及互评由组员确认。

## 八、不足与改进
四文件逐项替换仍有短暂跨版本读取窗口。后续用版本目录统一切换，并扩展对自定义日志格式与计划任务冲突的检查。历史记录见[原设计稿](archive/integration/design-report.md)，最新复现以本页和[六步讲稿](demo.md)为准。
