.PHONY: build up check report

SHELL := /bin/bash
ROOT := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
ENV_FILE := $(ROOT).env

# Read simple KEY=VALUE entries without executing .env as shell code. Shell
# environment variables are imported by make and therefore take priority via
# the ?= assignments below.
define env_value
$(shell if [ -f "$(ENV_FILE)" ]; then awk -F= -v key="$(1)" '$$1 == key { value=$$0; sub(/^[^=]*=/, "", value); if (value ~ /^".*"$$/) { sub(/^"/, "", value); sub(/"$$/, "", value) } else if (value ~ /^'"'"'.*'"'"'$$/) { sub(/^'"'"'/, "", value); sub(/'"'"'$$/, "", value) } print value; exit }' "$(ENV_FILE)"; fi)
endef

COMPOSE_PROJECT_NAME ?= $(call env_value,COMPOSE_PROJECT_NAME)
COMPOSE_FILE ?= $(call env_value,COMPOSE_FILE)
DEPLOY_SERVICES ?= $(call env_value,DEPLOY_SERVICES)
ANALYZE_SCRIPT ?= $(call env_value,ANALYZE_SCRIPT)
CHECK_SCRIPT ?= $(call env_value,CHECK_SCRIPT)
LOG_PATH ?= $(call env_value,LOG_PATH)
TOP_N ?= $(call env_value,TOP_N)
REPORT_DIR ?= $(call env_value,REPORT_DIR)

path_value = $(if $(filter /%,$(1)),$(1),$(ROOT)$(1))
COMPOSE_FILE_PATH := $(call path_value,$(COMPOSE_FILE))
ANALYZE_SCRIPT_PATH := $(call path_value,$(ANALYZE_SCRIPT))
CHECK_SCRIPT_PATH := $(call path_value,$(CHECK_SCRIPT))
LOG_PATH_VALUE := $(call path_value,$(LOG_PATH))
REPORT_DIR_PATH := $(call path_value,$(REPORT_DIR))

# 首次 make demo 在执行 init.sh 后才有配置，避免导出空值覆盖新建的 .env。
ifneq ($(wildcard $(ENV_FILE)),)
export COMPOSE_PROJECT_NAME COMPOSE_FILE DEPLOY_SERVICES ANALYZE_SCRIPT CHECK_SCRIPT LOG_PATH TOP_N REPORT_DIR
endif

define require_make_value
@[ -n "$($(1))" ] || { echo "缺少配置: $(1)" >&2; exit 2; }
endef

build:
	$(call require_make_value,COMPOSE_PROJECT_NAME)
	$(call require_make_value,COMPOSE_FILE)
	$(call require_make_value,DEPLOY_SERVICES)
	cd "$(ROOT)" && docker compose --project-name "$(COMPOSE_PROJECT_NAME)" --project-directory "$(ROOT)" -f "$(COMPOSE_FILE_PATH)" build $(DEPLOY_SERVICES)

up:
	$(call require_make_value,COMPOSE_PROJECT_NAME)
	$(call require_make_value,COMPOSE_FILE)
	$(call require_make_value,DEPLOY_SERVICES)
	cd "$(ROOT)" && docker compose --project-name "$(COMPOSE_PROJECT_NAME)" --project-directory "$(ROOT)" -f "$(COMPOSE_FILE_PATH)" up -d --no-recreate $(DEPLOY_SERVICES)

check:
	$(call require_make_value,CHECK_SCRIPT)
	cd "$(ROOT)" && COMPOSE_PROJECT_NAME="$(COMPOSE_PROJECT_NAME)" COMPOSE_FILE="$(COMPOSE_FILE)" bash "$(CHECK_SCRIPT_PATH)"

report:
	$(call require_make_value,ANALYZE_SCRIPT)
	$(call require_make_value,LOG_PATH)
	$(call require_make_value,TOP_N)
	$(call require_make_value,REPORT_DIR)
	@# 只公开默认 Web 目录中的四份报告，保留自定义输出的权限策略。
	@if [[ "$(REPORT_DIR_PATH)" == "$(ROOT)out" ]]; then \
		mkdir -p -m 755 -- "$(ROOT)out" || exit 1; \
		for file in "$(ROOT)out" "$(ROOT)out"/{report.md,summary.csv,summary.json,report-snapshot.html}; do \
			[[ ! -L "$$file" ]] || { echo "拒绝写入报告符号链接: $$file" >&2; exit 1; }; \
		done; \
	fi
	cd "$(ROOT)" && bash "$(ANALYZE_SCRIPT_PATH)" --log "$(LOG_PATH_VALUE)" --top "$(TOP_N)" --out "$(REPORT_DIR_PATH)"
	@if [[ "$(REPORT_DIR_PATH)" == "$(ROOT)out" ]]; then \
		chmod 644 -- "$(ROOT)out"/{report.md,summary.csv,summary.json,report-snapshot.html}; \
	fi


# =============================================================================
# 容器与镜像模块（M3/M4 + 选做①③⑤）—— 由杨溪源维护
# 复用上面的 COMPOSE_PROJECT_NAME / COMPOSE_FILE，保证与 deploy.sh 操作同一个项目
# =============================================================================
DC := docker compose --project-name "$(COMPOSE_PROJECT_NAME)" --project-directory "$(ROOT)" -f "$(COMPOSE_FILE_PATH)"

.PHONY: env ps health logs shell db-shell down destroy verify size backup \
        backup-list restore drill rotate offline lint clean sample-logs

.PHONY: demo
demo: ## 初始化、按需生成样例、部署并巡检
	cd "$(ROOT)" && bash ./init.sh
	cd "$(ROOT)" && bash ./deploy.sh --sample
	cd "$(ROOT)" && bash ./check.sh
	@echo "巡检通过"

env: ## 生成 .env（调用 init.sh，不覆盖已有文件）
	cd "$(ROOT)" && bash ./init.sh

ps: ## 查看服务状态（含健康）
	$(DC) ps

health: ## 打印 web/db 健康状态
	@printf 'web : %s\n' "$$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' logops-web 2>/dev/null || echo missing)"
	@printf 'db  : %s\n' "$$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' logops-db 2>/dev/null || echo missing)"

logs: ## 跟踪 web 日志
	$(DC) logs -f --tail=100 web

shell: ## 进 web 容器（验证非 root）
	$(DC) exec web sh

db-shell: ## 进数据库客户端
	$(DC) exec db sh -lc 'mariadb -u"$$MARIADB_USER" -p"$$MARIADB_PASSWORD" "$$MARIADB_DATABASE"'

down: ## 停止并删除容器（保留卷与宿主目录数据）
	$(DC) down

destroy: ## 【危险】连数据卷一起删
	@printf '\033[31m即将删除数据库卷 logops_db_data，输入 yes 继续：\033[0m '; read ans; [ "$$ans" = "yes" ] || { echo 已取消; exit 1; }
	$(DC) down -v

verify: ## 容器模块一键验收（生成 docs/验收记录-实测.md）
	cd "$(ROOT)" && bash ./tests/verify-container.sh

size: ## 重建镜像并刷新体积对比表（docs/02-镜像体积对比.md）
	cd "$(ROOT)" && bash ./tests/measure-images.sh

backup: ## 全量备份（db + logs + report）
	cd "$(ROOT)" && bash ./backup.sh

backup-list: ## 列出已有备份
	cd "$(ROOT)" && bash ./backup.sh --list

restore: ## 恢复：make restore ARCHIVE=backups/xxx.tar.gz
	@test -n "$(ARCHIVE)" || { printf '用法: make restore ARCHIVE=backups/logops-all-xxx.tar.gz\n'; exit 2; }
	cd "$(ROOT)" && bash ./backup.sh --restore "$(ARCHIVE)" --yes

drill: ## 备份恢复演练（生成 docs/03-备份恢复演练记录.md）
	cd "$(ROOT)" && bash ./tests/backup-drill.sh

rotate: ## 验证日志按天轮转 + 7 天保留
	cd "$(ROOT)" && bash ./tests/verify-log-rotation.sh

archive-logs: ## 归档 web/db 容器日志并清理过期归档（7 天）
	cd "$(ROOT)" && bash ./scripts/archive-container-logs.sh

verify-archive: ## 验证容器日志归档与 7 天边界（临时目录，不需要 Docker）
	cd "$(ROOT)" && bash ./tests/verify-container-log-archive.sh

offline: ## 导出离线镜像包到 dist/images/
	cd "$(ROOT)" && bash ./scripts/prepare-offline.sh

lint: ## ShellCheck 全量检查
	@command -v shellcheck >/dev/null || { printf '未安装 shellcheck：sudo apt install shellcheck\n'; exit 3; }
	cd "$(ROOT)" && shellcheck -x backup.sh docker/*.sh scripts/*.sh tests/*.sh

clean: ## 清理演练/构建临时产物（不删数据）
	rm -rf "$(ROOT)out/verify" "$(ROOT)out/build-logs" "$(ROOT)out/drill"

sample-logs: ## 生成 10 万行样例访问日志（data/logs/access.log）
	cd "$(ROOT)" && bash ./scripts/gen-sample-logs.sh
