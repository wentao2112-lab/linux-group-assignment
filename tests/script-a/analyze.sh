#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

log_path=''
top_n=''
out_dir=''
while (($# > 0)); do
    case "$1" in
        --log) (($# >= 2)) || { printf '%s\n' 'missing --log value' >&2; exit 2; }; log_path=$2; shift 2 ;;
        --top) (($# >= 2)) || { printf '%s\n' 'missing --top value' >&2; exit 2; }; top_n=$2; shift 2 ;;
        --out) (($# >= 2)) || { printf '%s\n' 'missing --out value' >&2; exit 2; }; out_dir=$2; shift 2 ;;
        --help|-h) printf '%s\n' 'usage: analyze.sh --log PATH --top N --out DIR'; exit 0 ;;
        *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
    esac
done
[[ -n "$log_path" && -n "$top_n" && -n "$out_dir" ]] || { printf '%s\n' 'all three analysis arguments are required' >&2; exit 2; }
[[ "$top_n" =~ ^[1-9][0-9]*$ ]] || { printf '%s\n' '--top must be positive' >&2; exit 2; }
if [[ ${P02_ANALYZE_FAIL:-0} == 1 ]]; then
    printf '%s\n' 'intentional P02 analysis failure' >&2
    exit 41
fi
[[ -f "$log_path" ]] || { printf 'log not found: %s\n' "$log_path" >&2; exit 1; }
mkdir -p "$out_dir"
total=$(awk 'END { print NR + 0 }' "$log_path")
printf '# P02 LogOps Report\n\n- log: `%s`\n- top_n: %s\n- total_records: %s\n' "$log_path" "$top_n" "$total" > "$out_dir/report.md"
printf 'metric,value\ntotal_records,%s\ntop_n,%s\n' "$total" "$top_n" > "$out_dir/summary.csv"
