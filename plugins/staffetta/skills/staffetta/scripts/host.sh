# The local model's host, to source after common.sh and load_plan. Generic on purpose: the host is
# an Ollama URL; whether it is busy and how to switch it on are optional commands you configure.
#   STAFFETTA_LOCAL=on              the local model is used at all (default off)
#   STAFFETTA_OLLAMA_URL            e.g. http://my-gpu-box:11434 (required when on)
#   STAFFETTA_HOST_STATUS_CMD       optional: prints free, busy or off (e.g. someone is gaming on it)
#   STAFFETTA_HOST_WAKE_CMD         optional: switches the host on (e.g. Wake-on-LAN)
#   STAFFETTA_WAKE_SECONDS          how long to wait for Ollama after the wake command (default 180)
#   STAFFETTA_HOST_ALWAYS=1         treat busy as free
# Ollama has no authentication: expose it only on a network you trust.

ollama_url() {  # prints STAFFETTA_OLLAMA_URL without a trailing slash; exit 2 if it is missing
  [ -n "${STAFFETTA_OLLAMA_URL:-}" ] || { echo "STAFFETTA_OLLAMA_URL is not set" >&2; return 2; }
  printf '%s\n' "${STAFFETTA_OLLAMA_URL%/}"
}

ollama_answers() {  # exit 0 if Ollama answers at the configured URL
  local u; u="$(ollama_url 2>/dev/null)" || return 1
  curl -s -m 3 -o /dev/null "$u/api/version"
}

host_status() {  # prints free, busy or off; exit 0 only for free
  local s
  if ! local_enabled; then echo off; return 1; fi
  if [ -n "${STAFFETTA_HOST_STATUS_CMD:-}" ]; then
    s="$(timeout 25 bash -c "$STAFFETTA_HOST_STATUS_CMD" 2>/dev/null | awk 'NF { print $1; exit }')"
    case "$s" in free|busy|off) ;; *) s=off ;; esac
  elif ollama_answers; then s=free
  else s=off
  fi
  [ "$s" = busy ] && [ "${STAFFETTA_HOST_ALWAYS:-0}" = 1 ] && s=free
  echo "$s"
  [ "$s" = free ]
}

host_wake() {  # exit 0 if Ollama answers, after the wake command if it was needed
  local i n
  local_enabled || return 1
  ollama_answers && return 0
  [ -n "${STAFFETTA_HOST_WAKE_CMD:-}" ] || return 1
  # A wake command that hangs (e.g. ssh to an unreachable relay) must not block the chain.
  timeout "${STAFFETTA_WAKE_SECONDS:-180}" bash -c "$STAFFETTA_HOST_WAKE_CMD" >/dev/null 2>&1 || return 1
  n=$(( (${STAFFETTA_WAKE_SECONDS:-180} + 4) / 5 ))
  for i in $(seq 1 "$n"); do
    ollama_answers && return 0
    sleep 5
  done
  return 1
}
