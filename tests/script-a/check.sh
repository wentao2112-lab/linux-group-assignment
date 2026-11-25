#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

env_value() {
    local key=$1
    if [[ -v "$key" ]]; then
        printf '%s\n' "${!key}"
        return
    fi
    awk -F= -v key="$key" '$1 == key { sub(/^[^=]*=/, ""); print; exit }' "$SCRIPT_DIR/.env"
}

resolve_path() {
    local value=$1
    if [[ "$value" = /* ]]; then
        printf '%s\n' "$value"
    else
        printf '%s/%s\n' "$SCRIPT_DIR" "$value"
    fi
}

COMPOSE_PROJECT_NAME=$(env_value COMPOSE_PROJECT_NAME)
COMPOSE_FILE=$(env_value COMPOSE_FILE)
HEALTH_SERVICES=$(env_value HEALTH_SERVICES)
compose_file=$(resolve_path "$COMPOSE_FILE")
compose=(docker compose --project-name "$COMPOSE_PROJECT_NAME" --project-directory "$SCRIPT_DIR" -f "$compose_file")
IFS=' ' read -r -a services <<< "$HEALTH_SERVICES"
for service in "${services[@]}"; do
    ids=$("${compose[@]}" ps -q "$service")
    [[ -n "$ids" ]] || { printf 'missing service: %s\n' "$service" >&2; exit 1; }
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        state=$(docker inspect --format '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id")
        [[ "$state" == 'running|healthy' ]] || { printf 'unhealthy %s: %s\n' "$service" "$state" >&2; exit 1; }
    done <<< "$ids"
done
printf 'all services healthy\n'
