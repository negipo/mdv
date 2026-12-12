#!/usr/bin/env bash
command="$(jq -r '.tool_input.command // empty')"
printf '%s\n' "$command" | grep -qE '(^|[;&|(]|[[:space:]])git[[:space:]]+commit([[:space:]]|$)' || exit 0

if ! output="$(npm run lint 2>&1)"; then
  printf '%s\n' "$output" | tail -40 >&2
  exit 2
fi

exit 0
