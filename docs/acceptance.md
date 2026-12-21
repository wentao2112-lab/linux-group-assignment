# 课程验收清单

前十二项对应周检，最后两项现场评价。当前固定样本取自 tests/fixtures/access.log.gz，Ubuntu 证据指课程设计报告内原虚拟机记录。本轮 Git Bash 测试没有连接 Docker。用 [独立虚拟机演练](weeks.md) 复测新分支。

| 序号 | 判据 | 已有证据和当场核查 |
| --- | --- | --- |
| 01 | 克隆与说明 | Git 包克隆后查状态、脚本执行位和 README 首屏三条命令。 |
| 02 | 初始化幂等 | [隔离测试](evidence/mock-docker.txt)及原 Ubuntu 截图。两次摘要相同。 |
| 03 | 缺 Docker | [命令替身](evidence/mock-docker.txt)返回 1。Ubuntu 用临时 PATH 实测。 |
| 04 | 帮助与缺参 | [40 项回归](evidence/analysis-40.txt)及[边界用例](evidence/edge-cases.txt)。帮助 0，缺参 2。 |
| 05 | 统计正确 | [固定样本 55 项核算](evidence/sample-100k.txt)全一致。总数 100000，IP 15971，5xx 1431。 |
| 06 | 输出完整 | report.md 含六类指标。[Excel 16.0 只读打开](evidence/excel.txt)得到 56 行 2 列，含表头。 |
| 07 | 镜像和服务 | 原 Ubuntu 记录约 46.0 MiB，健康接口和页面可访问。现场再看 images、curl。 |
| 08 | 非 root | 原 Ubuntu 记录用户名 nginx，重查 whoami。 |
| 09 | 健康 | 原 Ubuntu 记录 web、db 均 healthy，复查 ps 和 HTTP JSON 内容。 |
| 10 | 持久化 | 原 Ubuntu 挂载和数据库记录截图。新版本用 inspect 及五项 sha256sum -c 复测。 |
| 11 | 告警 | 原 Ubuntu 停服返回 1，恢复 0，alert.log 保留旧记录。现场复验。 |
| 12 | 十分钟部署 | 历史新目录复用了缓存，缺少本版全程计时。演练记录从本地 clone 到页面及 JSON 的秒数和缓存条件。 |
| 13 | 设计取舍 | [逐句稿](demo.md)与设计 PPT，现场评定。 |
| 14 | 组员应答 | [按周看源码与问答](weeks.md)，由各模块负责人回答。 |

## 样本身份

解压后 SHA-256 为 `1c979155cc04b0c2207eb6c3c3dc2eddf410a324550b69901f9434c448989212`。用 `gzip -dc tests/fixtures/access.log.gz | sha256sum` 核验。默认生成器按当天回溯七天，不同 awk 实现的伪随机序列可能不同。历史证据参见 [集成前清单](archive/integration/acceptance.md)。
