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

export COMPOSE_PROJECT_NAME COMPOSE_FILE DEPLOY_SERVICES ANALYZE_SCRIPT CHECK_SCRIPT LOG_PATH TOP_N REPORT_DIR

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
	cd "$(ROOT)" && bash "$(ANALYZE_SCRIPT_PATH)" --log "$(LOG_PATH_VALUE)" --top "$(TOP_N)" --out "$(REPORT_DIR_PATH)"
