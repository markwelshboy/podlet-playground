#!/usr/bin/env bash
# ======================================================================
# podlet-session.sh — pod-session clock and usage-summary override
# ======================================================================
# Container/kernel uptime can predate a RunPod/Vast pod by days or weeks.
# Runtime notifications should report the lifetime of this pod session instead.
#
# Keep the variable names compatible with pod-runtime/helpers_session.sh.

: "${POD_TIMEZONE:=America/Los_Angeles}"
export POD_TIMEZONE
export TZ="${POD_TIMEZONE}"

# A launcher/template may provide an earlier epoch to define the session boundary
# explicitly. Otherwise the first source of this helper marks pod startup.
if [[ -z "${POD_SESSION_STARTED_AT_EPOCH:-}" ]]; then
  export POD_SESSION_STARTED_AT_EPOCH="$(date +%s)"
fi

if [[ -z "${POD_SESSION_STARTED_AT:-}" ]]; then
  export POD_SESSION_STARTED_AT="$(date -d "@${POD_SESSION_STARTED_AT_EPOCH}" '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null || date '+%Y-%m-%d %H:%M:%S %Z')"
fi

pod_session_age_seconds() {
  local now started
  now="$(date +%s)"
  started="${POD_SESSION_STARTED_AT_EPOCH:-$now}"
  [[ "$started" =~ ^[0-9]+$ ]] || started="$now"

  if (( now < started )); then
    printf '0\n'
  else
    printf '%s\n' "$((now - started))"
  fi
}

pod_session_age_human() {
  local total days hours minutes seconds
  total="$(pod_session_age_seconds)"
  days=$((total / 86400))
  hours=$(((total % 86400) / 3600))
  minutes=$(((total % 3600) / 60))
  seconds=$((total % 60))

  if (( days > 0 )); then
    printf '%dd %dh %dm\n' "$days" "$hours" "$minutes"
  elif (( hours > 0 )); then
    printf '%dh %dm\n' "$hours" "$minutes"
  elif (( minutes > 0 )); then
    printf '%dm %ds\n' "$minutes" "$seconds"
  else
    printf '%ds\n' "$seconds"
  fi
}

# Override podlet-ops.sh's generic summary. disk_watch and pod_nag both call
# pod_usage_summary(), so they automatically gain the correct session clock.
pod_usage_summary() {
  local host now session_started session_age
  local root_use root_avail ws_use ws_avail

  host="$(hostname 2>/dev/null || echo unknown)"
  now="$(date '+%Y-%m-%d %H:%M:%S %Z')"
  session_started="${POD_SESSION_STARTED_AT:-$(date -d "@${POD_SESSION_STARTED_AT_EPOCH}" '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null || printf 'unknown')}"
  session_age="$(pod_session_age_human)"

  root_use="$(df -hP / 2>/dev/null | awk 'NR==2{print $5}')"
  root_avail="$(df -hP / 2>/dev/null | awk 'NR==2{print $4}')"
  ws_use="$(df -hP /workspace 2>/dev/null | awk 'NR==2{print $5}')"
  ws_avail="$(df -hP /workspace 2>/dev/null | awk 'NR==2{print $4}')"

  cat <<EOF
Host:          ${host}
Time:          ${now}
Session start: ${session_started:-unknown}
Session age:   ${session_age:-unknown}
root:          ${root_use:-?} used, ${root_avail:-?} free
workspace:     ${ws_use:-?} used, ${ws_avail:-?} free
EOF
}
