#!/usr/bin/env bash
# Shared JSON output for the preflight and runtime verification commands.

check_report_checks=()
check_report_complete=0

check_report_emit() {
  local exit_code="$1"
  if (( ! check_report_complete )); then
    check_report_checks+=(report_incomplete failed "Run the command without --json for diagnostics.")
  fi
  printf '%s\0' "${check_report_checks[@]}" | python3 -c '
import json
import sys

fields = sys.stdin.buffer.read().decode().split("\0")[:-1]
checks = [
    {"id": check, "status": status, "next_step": next_step or None}
    for check, status, next_step in zip(fields[::3], fields[1::3], fields[2::3], strict=True)
]
print(json.dumps({"schema_version": 1, "ok": sys.argv[1] == "0", "checks": checks}, indent=2))
' "$exit_code" >&3
}

check_report_start() {
  if ! command -v python3 >/dev/null 2>&1; then
    echo "ERROR: JSON output requires Python 3." >&2
    exit 2
  fi
  exec 3>&1 1>/dev/null 2>&1
  trap 'check_report_emit "$?"' EXIT
}

check_report_record() {
  check_report_checks+=("$1" "$2" "${3:-}")
}
