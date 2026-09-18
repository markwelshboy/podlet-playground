#!/usr/bin/env bash
# Generic pod operational helpers derived from pod-runtime behavior.
# Deliberately contains no ComfyUI/model assumptions.

: "${NETWORK_TEST_ENABLE:=true}"
: "${NETWORK_HF_TEST_ENABLE:=true}"
: "${NETWORK_HF_TEST_URL:=https://aws.cdn.hf.co/fast/5gb}"
: "${NETWORK_HF_STREAMS:=8}"
: "${NETWORK_HF_STREAM_BYTES:=268435456}"
: "${NETWORK_HF_TIMEOUT_SECONDS:=10}"
: "${NETWORK_HF_WARN_MBPS:=100}"
: "${NETWORK_HF_CRITICAL_MBPS:=50}"
: "${NETWORK_HF_RETEST_ON_WARN:=true}"
: "${NETWORK_HF_RETEST_DELAY_SECONDS:=2}"
: "${NETWORK_TEST_TOTAL_TIMEOUT_SECONDS:=45}"

: "${NETWORK_HOME_TEST_ENABLE:=auto}"
: "${NETWORK_HOME_TEST_URL:=}"
: "${NETWORK_HOME_CLIENT_CERT_B64:=}"
: "${NETWORK_HOME_CLIENT_KEY_B64:=}"
: "${NETWORK_HOME_CLIENT_CERT:=}"
: "${NETWORK_HOME_CLIENT_KEY:=}"
: "${NETWORK_HOME_STREAMS:=1}"
: "${NETWORK_HOME_TEST_BYTES:=536870912}"
: "${NETWORK_HOME_TIMEOUT_SECONDS:=6}"
: "${NETWORK_HOME_WARN_MBPS:=25}"
: "${NETWORK_HOME_CRITICAL_MBPS:=10}"
: "${NETWORK_HOME_KEEP_CLIENT_FILES:=false}"
: "${NETWORK_LOG_FILE:=/workspace/logs/network_probe.json}"

wrap() {
  local outfile="${1:-output.txt}"
  
  echo "Paste your commands, then press Ctrl-D on an empty line:" >&2
  
  # 1. Capture text
  # 2. Strip Windows carriage returns
  # 3. Convert invisible non-breaking spaces (U+00A0) to normal spaces
  # 4. Delete ALL blank lines (this fixes the \ continuation break)
  local pasted_text
  pasted_text=$(cat | tr -d '\r' | sed $'s/\xc2\xa0/ /g' | sed '/^[[:space:]]*$/d')
  
  local wrapped_command="{
$pasted_text
} > \"$outfile\" 2>&1"

  echo -e "\n--- Wrapped Command ---" >&2
  echo "$wrapped_command"
  echo -e "-----------------------\n" >&2

  local b64
  b64=$(printf "%s" "$wrapped_command" | base64 -w 0)
  printf "\033]52;c;%s\a" "$b64" >&2
  
  echo -en "✅ Copied via WezTerm OSC 52.\n\n🚀 Run this command immediately? (y/n) " >&2
  
  read -r -n 1 answer
  echo >&2
  
  if [[ "$answer" =~ ^[Yy]$ ]]; then
    echo "Running..." >&2
    eval "$wrapped_command"
    echo "Done! Output captured in: $outfile" >&2
  else
    echo "Canceled. It is still in your clipboard if you need it." >&2
  fi
}

alias capture='mkdir -p /workspace/captures ; wrap /workspace/captures/output.txt'
alias send-cap='capture ; send-phone /workspace/captures/output.txt'

telegram_send() {
  local msg="${1:-}"
  [[ -n "${TELEGRAM_BOT_TOKEN:-}" && -n "${TELEGRAM_CHAT_ID:-}" ]] || return 0
  command -v curl >/dev/null 2>&1 || return 0
  curl -sS --max-time 10 \
    -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
    -d "chat_id=${TELEGRAM_CHAT_ID}" \
    --data-urlencode "text=${msg}" \
    -d "disable_web_page_preview=true" \
    -d "parse_mode=HTML" \
    >/dev/null 2>&1 || true
}

tg() { telegram_send "$@"; }

pod_usage_summary() {
  local host now uptime_human root_use root_avail ws_use ws_avail
  host="$(hostname 2>/dev/null || echo unknown)"
  now="$(date '+%Y-%m-%d %H:%M:%S %Z')"
  uptime_human="$(uptime -p 2>/dev/null | sed 's/^up //' || true)"
  root_use="$(df -hP / 2>/dev/null | awk 'NR==2{print $5}')"
  root_avail="$(df -hP / 2>/dev/null | awk 'NR==2{print $4}')"
  ws_use="$(df -hP /workspace 2>/dev/null | awk 'NR==2{print $5}')"
  ws_avail="$(df -hP /workspace 2>/dev/null | awk 'NR==2{print $4}')"

  cat <<EOF
Host:       ${host}
Time:       ${now}
Uptime:     ${uptime_human:-unknown}
root:       ${root_use:-?} used, ${root_avail:-?} free
workspace:  ${ws_use:-?} used, ${ws_avail:-?} free
EOF
}

disk_watch_start() {
  local path="/"
  local warn="${POD_DISK_WARN:-85}"
  local crit="${POD_DISK_CRIT:-92}"
  local interval="${POD_DISK_INTERVAL:-10}"
  local log=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --path) path="${2:?--path requires a value}"; shift 2 ;;
      --warn) warn="${2:?--warn requires a value}"; shift 2 ;;
      --crit) crit="${2:?--crit requires a value}"; shift 2 ;;
      --interval) interval="${2:?--interval requires a value}"; shift 2 ;;
      --log) log="${2:?--log requires a value}"; shift 2 ;;
      -h|--help)
        cat <<'EOF'
disk_watch_start [--path /] [--warn 85] [--crit 92] [--interval 10] [--log FILE]
Environment defaults: POD_DISK_WARN, POD_DISK_CRIT, POD_DISK_INTERVAL
Optional Telegram: TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID
EOF
        return 0
        ;;
      *) echo "disk_watch_start: unknown option: $1" >&2; return 2 ;;
    esac
  done

  [[ "$warn" =~ ^[0-9]+$ && "$crit" =~ ^[0-9]+$ && "$interval" =~ ^[1-9][0-9]*$ ]] || {
    echo "disk_watch_start: invalid threshold/interval" >&2
    return 2
  }

  local sink="/dev/stdout"
  if [[ -n "$log" ]]; then
    mkdir -p "$(dirname "$log")" 2>/dev/null || true
    sink="$log"
  fi

  printf '[%s] disk_watch starting on %s path=%s warn=%s crit=%s interval=%ss\n' \
    "$(date -Is)" "$(hostname)" "$path" "$warn" "$crit" "$interval" >>"$sink" 2>/dev/null || true

  (
    local last_level="ok"
    telegram_send "📦 disk_watch started
<pre>
$(pod_usage_summary)
watch path: ${path}
warn: ${warn}%  crit: ${crit}%
interval: ${interval}s
</pre>"

    while true; do
      local use avail mounted level line
      use="$(df -P "$path" 2>/dev/null | awk 'NR==2{gsub("%","",$5); print $5}')"
      avail="$(df -hP "$path" 2>/dev/null | awk 'NR==2{print $4}')"
      mounted="$(df -P "$path" 2>/dev/null | awk 'NR==2{print $6}')"

      if [[ -z "${use:-}" ]]; then
        printf '[%s] disk_watch WARN: df failed for path=%s\n' "$(date -Is)" "$path" >>"$sink"
        telegram_send "⚠️ disk_watch df failed for path=${path}
<pre>$(pod_usage_summary)</pre>"
        sleep "$interval"
        continue
      fi

      level="ok"
      if (( use >= crit )); then level="CRIT"
      elif (( use >= warn )); then level="WARN"
      fi

      if [[ "$level" != "$last_level" ]]; then
        line="$(printf '[%s] disk_watch %s: %s%% used (avail %s) on %s (mount %s)\n' \
          "$(date -Is)" "$level" "$use" "$avail" "$path" "${mounted:-?}")"
        printf '%s' "$line" >>"$sink"

        case "$level" in
          WARN)
            telegram_send "⚠️ Disk Warning
<pre>
path: ${path}
mount: ${mounted}
used: ${use}%
avail: ${avail}

$(pod_usage_summary)</pre>"
            ;;
          CRIT)
            telegram_send "🛑 Disk CRITICAL
<pre>
path: ${path}
mount: ${mounted}
used: ${use}%
avail: ${avail}

$(pod_usage_summary)</pre>"
            ;;
          ok)
            telegram_send "✅ Disk back to OK
<pre>
path: ${path}
mount: ${mounted}
used: ${use}%
avail: ${avail}

$(pod_usage_summary)</pre>"
            ;;
        esac
        last_level="$level"
      fi
      sleep "$interval"
    done
  ) &

  local pid=$!
  echo "$pid" >/tmp/disk_watch.pid
  echo "[disk_watch] started (pid=$pid) path=$path warn=$warn crit=$crit interval=${interval}s log=${log:-stdout}"
}

disk_watch_stop() {
  local pid=""
  [[ -f /tmp/disk_watch.pid ]] && pid="$(cat /tmp/disk_watch.pid)"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    rm -f /tmp/disk_watch.pid
    echo "[disk_watch] stopped (pid=$pid)"
  else
    rm -f /tmp/disk_watch.pid
    echo "[disk_watch] not running"
  fi
}

pod_nag() {
  local interval="${POD_NAG_INTERVAL:-3600}"
  local log=""
  local message=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --interval) interval="${2:?--interval requires a value}"; shift 2 ;;
      --log) log="${2:?--log requires a value}"; shift 2 ;;
      --message) message="${2:?--message requires a value}"; shift 2 ;;
      -h|--help)
        cat <<'EOF'
pod_nag [--interval 3600] [--log FILE] [--message TEXT]
Environment default: POD_NAG_INTERVAL
Telegram: TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID
EOF
        return 0
        ;;
      *) echo "pod_nag: unknown option: $1" >&2; return 2 ;;
    esac
  done

  [[ "$interval" =~ ^[1-9][0-9]*$ ]] || { echo "pod_nag: invalid interval" >&2; return 2; }

  local sink="/dev/stdout"
  if [[ -n "$log" ]]; then
    mkdir -p "$(dirname "$log")" 2>/dev/null || true
    sink="$log"
  fi

  (
    printf '[%s] pod_nag started on %s (interval=%ss)\n' "$(date -Is)" "$(hostname)" "$interval" >>"$sink"
    telegram_send "🔔 pod_nag started
<pre>
$(pod_usage_summary)
interval: ${interval}s</pre>"

    while true; do
      local msg
      if [[ -n "$message" ]]; then
        msg="🔔 ${message}
<pre>
$(pod_usage_summary)

Remember to kill it if you're done.</pre>"
      else
        msg="💸 Pod still up
<pre>
$(pod_usage_summary)

Remember to kill it if you're done.</pre>"
      fi
      telegram_send "$msg"
      printf '[%s] pod_nag heartbeat sent\n' "$(date -Is)" >>"$sink"
      sleep "$interval"
    done
  ) &

  local pid=$!
  echo "$pid" >/tmp/pod_nag.pid
  echo "[pod_nag] started (pid=$pid) interval=${interval}s log=${log:-stdout}"
}

pod_nag_stop() {
  local pid=""
  [[ -f /tmp/pod_nag.pid ]] && pid="$(cat /tmp/pod_nag.pid)"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    rm -f /tmp/pod_nag.pid
    echo "[pod_nag] stopped (pid=$pid)"
  else
    rm -f /tmp/pod_nag.pid
    echo "[pod_nag] not running"
  fi
}

_network_bool_true() {
  case "${1:-}" in 1|true|TRUE|yes|YES|on|ON) return 0 ;; *) return 1 ;; esac
}

_network_num_ge() { awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN { exit !(a >= b) }'; }
_network_num_lt() { awk -v a="${1:-0}" -v b="${2:-0}" 'BEGIN { exit !(a < b) }'; }
_network_mbps_to_mib_s() { awk -v mbps="${1:-0}" 'BEGIN { printf "%.1f", (mbps * 1000000 / 8) / 1048576 }'; }

_network_classify() {
  local mbps="${1:-0}" warn="${2:-100}" critical="${3:-50}"
  if ! _network_num_ge "$mbps" 0.01; then printf 'failed'
  elif _network_num_lt "$mbps" "$critical"; then printf 'very-slow'
  elif _network_num_lt "$mbps" "$warn"; then printf 'slow'
  elif _network_num_ge "$mbps" 500; then printf 'excellent'
  elif _network_num_ge "$mbps" 200; then printf 'good'
  else printf 'acceptable'
  fi
}

_network_now_ns() { date +%s%N 2>/dev/null || printf '%s000000000\n' "$(date +%s)"; }
_network_elapsed_seconds() {
  awk -v s="$1" -v e="$2" 'BEGIN { d=(e-s)/1000000000; if (d <= 0) d=0.001; printf "%.6f", d }'
}

_network_measure_download_parallel() {
  local url="$1" streams="$2" bytes_per_stream="$3" timeout_s="$4"
  local cert="${5:-}" key="${6:-}"
  local tmp start_ns end_ns seconds i total=0 http_ok=0 streams_ok=0
  local range_end=$((bytes_per_stream - 1))
  local -a auth_args=()

  NETWORK_MEASURE_BYTES=0 NETWORK_MEASURE_SECONDS=0 NETWORK_MEASURE_MBPS=0
  NETWORK_MEASURE_HTTP_OK=0 NETWORK_MEASURE_STREAMS_OK=0
  [[ "$streams" =~ ^[1-9][0-9]*$ ]] || streams=1
  [[ "$bytes_per_stream" =~ ^[1-9][0-9]*$ ]] || return 1
  [[ -n "$cert" && -n "$key" ]] && auth_args=(--cert "$cert" --key "$key")

  tmp="$(mktemp -d /tmp/network-download.XXXXXX)" || return 1
  start_ns="$(_network_now_ns)"
  for ((i=1; i<=streams; i++)); do
    (
      curl -L -sS --connect-timeout 5 --max-time "$timeout_s" \
        --range "0-${range_end}" "${auth_args[@]}" -o /dev/null \
        -w '%{size_download}\n%{http_code}\n' "$url" \
        >"$tmp/$i.out" 2>"$tmp/$i.err" || true
    ) &
  done
  wait || true
  end_ns="$(_network_now_ns)"
  seconds="$(_network_elapsed_seconds "$start_ns" "$end_ns")"

  for ((i=1; i<=streams; i++)); do
    local bytes code
    bytes="$(sed -n '1p' "$tmp/$i.out" 2>/dev/null || true)"
    code="$(sed -n '2p' "$tmp/$i.out" 2>/dev/null || true)"
    [[ "$bytes" =~ ^[0-9]+$ ]] || bytes=0
    total=$((total + bytes))
    case "$code" in 200|206) http_ok=$((http_ok + 1)) ;; esac
    (( bytes > 0 )) && streams_ok=$((streams_ok + 1))
  done

  NETWORK_MEASURE_BYTES="$total"
  NETWORK_MEASURE_SECONDS="$seconds"
  NETWORK_MEASURE_MBPS="$(awk -v b="$total" -v s="$seconds" 'BEGIN { if (s <= 0) print "0.0"; else printf "%.1f", (b*8)/(s*1000000) }')"
  NETWORK_MEASURE_HTTP_OK="$http_ok"
  NETWORK_MEASURE_STREAMS_OK="$streams_ok"
  rm -rf "$tmp"
}

_network_measure_upload_parallel() {
  local url="$1" streams="$2" bytes_per_stream="$3" timeout_s="$4" cert="$5" key="$6"
  local tmp start_ns end_ns seconds i total=0 http_ok=0 streams_ok=0

  NETWORK_MEASURE_BYTES=0 NETWORK_MEASURE_SECONDS=0 NETWORK_MEASURE_MBPS=0
  NETWORK_MEASURE_HTTP_OK=0 NETWORK_MEASURE_STREAMS_OK=0
  [[ "$streams" =~ ^[1-9][0-9]*$ ]] || streams=1
  [[ "$bytes_per_stream" =~ ^[1-9][0-9]*$ ]] || return 1

  tmp="$(mktemp -d /tmp/network-upload.XXXXXX)" || return 1
  start_ns="$(_network_now_ns)"
  for ((i=1; i<=streams; i++)); do
    (
      (head -c "$bytes_per_stream" /dev/zero 2>/dev/null | \
        curl -L -sS --connect-timeout 5 --max-time "$timeout_s" \
          --cert "$cert" --key "$key" --data-binary @- -o /dev/null \
          -w '%{size_upload}\n%{http_code}\n' "$url" \
          >"$tmp/$i.out" 2>"$tmp/$i.err") || true
    ) &
  done
  wait || true
  end_ns="$(_network_now_ns)"
  seconds="$(_network_elapsed_seconds "$start_ns" "$end_ns")"

  for ((i=1; i<=streams; i++)); do
    local bytes code
    bytes="$(sed -n '1p' "$tmp/$i.out" 2>/dev/null || true)"
    code="$(sed -n '2p' "$tmp/$i.out" 2>/dev/null || true)"
    [[ "$bytes" =~ ^[0-9]+$ ]] || bytes=0
    total=$((total + bytes))
    [[ "$code" == 200 ]] && http_ok=$((http_ok + 1))
    (( bytes > 0 )) && streams_ok=$((streams_ok + 1))
  done

  NETWORK_MEASURE_BYTES="$total"
  NETWORK_MEASURE_SECONDS="$seconds"
  NETWORK_MEASURE_MBPS="$(awk -v b="$total" -v s="$seconds" 'BEGIN { if (s <= 0) print "0.0"; else printf "%.1f", (b*8)/(s*1000000) }')"
  NETWORK_MEASURE_HTTP_OK="$http_ok"
  NETWORK_MEASURE_STREAMS_OK="$streams_ok"
  rm -rf "$tmp"
}

_network_prepare_home_client() {
  NETWORK_HOME_CERT_PATH="${NETWORK_HOME_CLIENT_CERT:-}"
  NETWORK_HOME_KEY_PATH="${NETWORK_HOME_CLIENT_KEY:-}"
  NETWORK_HOME_CLIENT_FILES_CREATED=false
  if [[ -n "$NETWORK_HOME_CERT_PATH" && -n "$NETWORK_HOME_KEY_PATH" && -r "$NETWORK_HOME_CERT_PATH" && -r "$NETWORK_HOME_KEY_PATH" ]]; then
    return 0
  fi
  [[ -n "${NETWORK_HOME_CLIENT_CERT_B64:-}" && -n "${NETWORK_HOME_CLIENT_KEY_B64:-}" ]] || return 1
  command -v base64 >/dev/null 2>&1 || return 1
  mkdir -p /root/.secrets
  chmod 700 /root/.secrets
  NETWORK_HOME_CERT_PATH=/root/.secrets/network-test-client.crt
  NETWORK_HOME_KEY_PATH=/root/.secrets/network-test-client.key
  umask 077
  printf '%s' "$NETWORK_HOME_CLIENT_CERT_B64" | base64 -d >"$NETWORK_HOME_CERT_PATH" 2>/dev/null || return 1
  printf '%s' "$NETWORK_HOME_CLIENT_KEY_B64" | base64 -d >"$NETWORK_HOME_KEY_PATH" 2>/dev/null || return 1
  chmod 600 "$NETWORK_HOME_CERT_PATH" "$NETWORK_HOME_KEY_PATH"
  umask 0022
  NETWORK_HOME_CLIENT_FILES_CREATED=true
}

_network_cleanup_home_client() {
  if [[ "${NETWORK_HOME_CLIENT_FILES_CREATED:-false}" == true ]] && ! _network_bool_true "${NETWORK_HOME_KEEP_CLIENT_FILES:-false}"; then
    rm -f "${NETWORK_HOME_CERT_PATH:-}" "${NETWORK_HOME_KEY_PATH:-}"
  fi
  unset NETWORK_HOME_CLIENT_CERT_B64 NETWORK_HOME_CLIENT_KEY_B64
}

_network_write_json() {
  local path="$NETWORK_LOG_FILE"
  mkdir -p "$(dirname "$path")"
  jq -n \
    --arg timestamp "$(date -Is)" \
    --arg hostname "$(hostname 2>/dev/null || true)" \
    --arg pod_id "${RUNPOD_POD_ID:-}" \
    --arg public_ip "${RUNPOD_PUBLIC_IP:-}" \
    --arg hf_url "${NETWORK_HF_TEST_URL:-}" \
    --arg hf_class "${NETWORK_RESULT_HF_CLASS:-skipped}" \
    --arg home_url "${NETWORK_HOME_TEST_URL:-}" \
    --arg home_down_class "${NETWORK_RESULT_HOME_DOWN_CLASS:-skipped}" \
    --arg home_up_class "${NETWORK_RESULT_HOME_UP_CLASS:-skipped}" \
    --arg overall "${NETWORK_RESULT_OVERALL:-unknown}" \
    --argjson hf_enabled "${NETWORK_RESULT_HF_ENABLED:-false}" \
    --argjson home_enabled "${NETWORK_RESULT_HOME_ENABLED:-false}" \
    --argjson replace "${NETWORK_RESULT_REPLACE_RECOMMENDED:-false}" \
    --argjson hf_first "${NETWORK_RESULT_HF_FIRST_MBPS:-0}" \
    --argjson hf_mbps "${NETWORK_RESULT_HF_MBPS:-0}" \
    --argjson home_down "${NETWORK_RESULT_HOME_DOWN_MBPS:-0}" \
    --argjson home_up "${NETWORK_RESULT_HOME_UP_MBPS:-0}" \
    '{schema_version:1,timestamp:$timestamp,hostname:$hostname,pod:{runpod_pod_id:$pod_id,runpod_public_ip:$public_ip},huggingface:{enabled:$hf_enabled,url:$hf_url,first_mbps:$hf_first,mbps:$hf_mbps,classification:$hf_class},home:{enabled:$home_enabled,url:$home_url,download_mbps:$home_down,upload_mbps:$home_up,download_classification:$home_down_class,upload_classification:$home_up_class},overall:{classification:$overall,replace_recommended:$replace}}' \
    >"$path" 2>/dev/null || true
}

_network_send_warning() {
  local hf_bad=false home_bad=false hf_mib home_down_mib home_up_mib
  if [[ "${NETWORK_RESULT_HF_ENABLED:-false}" == true ]] && _network_num_ge "${NETWORK_RESULT_HF_MBPS:-0}" 0.01 && _network_num_lt "${NETWORK_RESULT_HF_MBPS:-0}" "$NETWORK_HF_WARN_MBPS"; then
    hf_bad=true
  fi
  if [[ "${NETWORK_RESULT_HOME_ENABLED:-false}" == true ]] && { ! _network_num_ge "${NETWORK_RESULT_HOME_DOWN_MBPS:-0}" 0.01 || ! _network_num_ge "${NETWORK_RESULT_HOME_UP_MBPS:-0}" 0.01 || _network_num_lt "${NETWORK_RESULT_HOME_DOWN_MBPS:-0}" "$NETWORK_HOME_WARN_MBPS" || _network_num_lt "${NETWORK_RESULT_HOME_UP_MBPS:-0}" "$NETWORK_HOME_WARN_MBPS"; }; then
    home_bad=true
  fi

  hf_mib="$(_network_mbps_to_mib_s "${NETWORK_RESULT_HF_MBPS:-0}")"
  home_down_mib="$(_network_mbps_to_mib_s "${NETWORK_RESULT_HOME_DOWN_MBPS:-0}")"
  home_up_mib="$(_network_mbps_to_mib_s "${NETWORK_RESULT_HOME_UP_MBPS:-0}")"

  if [[ "$hf_bad" == true ]]; then
    telegram_send "🚨🚨 VERY SLOW POD NETWORK 🚨🚨

HF/CDN download: ${NETWORK_RESULT_HF_MBPS} Mbps (~${hf_mib} MiB/s)
Warning threshold: ${NETWORK_HF_WARN_MBPS} Mbps

This will significantly affect large downloads and installs.

RECOMMENDATION: replace this pod."
  elif [[ "$home_bad" == true ]]; then
    telegram_send "⚠️ SLOW DIRECT HOME ↔ POD ROUTE

Home → Pod: ${NETWORK_RESULT_HOME_DOWN_MBPS} Mbps (~${home_down_mib} MiB/s)
Pod → Home: ${NETWORK_RESULT_HOME_UP_MBPS} Mbps (~${home_up_mib} MiB/s)
Warning threshold: ${NETWORK_HOME_WARN_MBPS} Mbps

HF/CDN: ${NETWORK_RESULT_HF_MBPS} Mbps (~${hf_mib} MiB/s)"
  fi
}

network_probe_startup() {
  local home_enabled=false home_ready=false
  NETWORK_RESULT_HF_ENABLED=false NETWORK_RESULT_HF_FIRST_MBPS=0 NETWORK_RESULT_HF_RETEST_MBPS=""
  NETWORK_RESULT_HF_MBPS=0 NETWORK_RESULT_HF_CLASS=skipped NETWORK_RESULT_HOME_ENABLED=false
  NETWORK_RESULT_HOME_DOWN_MBPS=0 NETWORK_RESULT_HOME_UP_MBPS=0
  NETWORK_RESULT_HOME_DOWN_CLASS=skipped NETWORK_RESULT_HOME_UP_CLASS=skipped
  NETWORK_RESULT_OVERALL=healthy NETWORK_RESULT_REPLACE_RECOMMENDED=false

  if ! _network_bool_true "$NETWORK_TEST_ENABLE"; then
    echo "[network] Startup qualification disabled (NETWORK_TEST_ENABLE=${NETWORK_TEST_ENABLE})."
    _network_write_json
    return 0
  fi
  if ! command -v curl >/dev/null 2>&1; then
    echo "[network] WARN: curl is unavailable; skipping startup qualification." >&2
    NETWORK_RESULT_OVERALL=probe-failed
    _network_write_json
    return 0
  fi

  echo ""
  echo "=== Startup network qualification ==="
  if _network_bool_true "$NETWORK_HF_TEST_ENABLE"; then
    NETWORK_RESULT_HF_ENABLED=true
    echo "[network] HF/CDN: ${NETWORK_HF_STREAMS} parallel streams, up to $((NETWORK_HF_STREAM_BYTES / 1048576)) MiB each, ${NETWORK_HF_TIMEOUT_SECONDS}s ceiling"
    _network_measure_download_parallel "$NETWORK_HF_TEST_URL" "$NETWORK_HF_STREAMS" "$NETWORK_HF_STREAM_BYTES" "$NETWORK_HF_TIMEOUT_SECONDS" || true
    NETWORK_RESULT_HF_FIRST_MBPS="$NETWORK_MEASURE_MBPS"
    NETWORK_RESULT_HF_MBPS="$NETWORK_MEASURE_MBPS"
    echo "[network] HF/CDN first pass: ${NETWORK_RESULT_HF_FIRST_MBPS} Mbps ($(_network_mbps_to_mib_s "$NETWORK_RESULT_HF_FIRST_MBPS") MiB/s)"

    if _network_bool_true "$NETWORK_HF_RETEST_ON_WARN" && { ! _network_num_ge "$NETWORK_RESULT_HF_MBPS" 0.01 || _network_num_lt "$NETWORK_RESULT_HF_MBPS" "$NETWORK_HF_WARN_MBPS"; }; then
      echo "[network] HF/CDN result is below ${NETWORK_HF_WARN_MBPS} Mbps; retesting once..."
      sleep "$NETWORK_HF_RETEST_DELAY_SECONDS"
      _network_measure_download_parallel "$NETWORK_HF_TEST_URL" "$NETWORK_HF_STREAMS" "$NETWORK_HF_STREAM_BYTES" "$NETWORK_HF_TIMEOUT_SECONDS" || true
      NETWORK_RESULT_HF_RETEST_MBPS="$NETWORK_MEASURE_MBPS"
      if _network_num_ge "$NETWORK_RESULT_HF_RETEST_MBPS" "$NETWORK_RESULT_HF_MBPS"; then NETWORK_RESULT_HF_MBPS="$NETWORK_RESULT_HF_RETEST_MBPS"; fi
      echo "[network] HF/CDN retest: ${NETWORK_RESULT_HF_RETEST_MBPS} Mbps ($(_network_mbps_to_mib_s "$NETWORK_RESULT_HF_RETEST_MBPS") MiB/s)"
    fi

    NETWORK_RESULT_HF_CLASS="$(_network_classify "$NETWORK_RESULT_HF_MBPS" "$NETWORK_HF_WARN_MBPS" "$NETWORK_HF_CRITICAL_MBPS")"
    if _network_num_ge "$NETWORK_RESULT_HF_MBPS" 0.01 && _network_num_lt "$NETWORK_RESULT_HF_MBPS" "$NETWORK_HF_WARN_MBPS"; then
      NETWORK_RESULT_OVERALL=slow-pod-network
      NETWORK_RESULT_REPLACE_RECOMMENDED=true
    elif ! _network_num_ge "$NETWORK_RESULT_HF_MBPS" 0.01; then
      NETWORK_RESULT_OVERALL=probe-failed
    fi
  fi

  case "$NETWORK_HOME_TEST_ENABLE" in
    auto|AUTO) [[ -n "$NETWORK_HOME_TEST_URL" ]] && home_enabled=true ;;
    *) _network_bool_true "$NETWORK_HOME_TEST_ENABLE" && home_enabled=true ;;
  esac

  if [[ "$home_enabled" == true ]]; then
    NETWORK_RESULT_HOME_ENABLED=true
    if _network_prepare_home_client; then
      home_ready=true
      local home_base="${NETWORK_HOME_TEST_URL%/}"
      echo "[network] Home HTTPS: ${NETWORK_HOME_STREAMS} stream(s), up to $((NETWORK_HOME_TEST_BYTES / 1048576)) MiB each, ${NETWORK_HOME_TIMEOUT_SECONDS}s per direction"
      _network_measure_download_parallel "${home_base}/download?bytes=${NETWORK_HOME_TEST_BYTES}" "$NETWORK_HOME_STREAMS" "$NETWORK_HOME_TEST_BYTES" "$NETWORK_HOME_TIMEOUT_SECONDS" "$NETWORK_HOME_CERT_PATH" "$NETWORK_HOME_KEY_PATH" || true
      NETWORK_RESULT_HOME_DOWN_MBPS="$NETWORK_MEASURE_MBPS"
      NETWORK_RESULT_HOME_DOWN_CLASS="$(_network_classify "$NETWORK_RESULT_HOME_DOWN_MBPS" "$NETWORK_HOME_WARN_MBPS" "$NETWORK_HOME_CRITICAL_MBPS")"
      echo "[network] Home → Pod: ${NETWORK_RESULT_HOME_DOWN_MBPS} Mbps ($(_network_mbps_to_mib_s "$NETWORK_RESULT_HOME_DOWN_MBPS") MiB/s)"
      _network_measure_upload_parallel "${home_base}/upload" "$NETWORK_HOME_STREAMS" "$NETWORK_HOME_TEST_BYTES" "$NETWORK_HOME_TIMEOUT_SECONDS" "$NETWORK_HOME_CERT_PATH" "$NETWORK_HOME_KEY_PATH" || true
      NETWORK_RESULT_HOME_UP_MBPS="$NETWORK_MEASURE_MBPS"
      NETWORK_RESULT_HOME_UP_CLASS="$(_network_classify "$NETWORK_RESULT_HOME_UP_MBPS" "$NETWORK_HOME_WARN_MBPS" "$NETWORK_HOME_CRITICAL_MBPS")"
      echo "[network] Pod → Home: ${NETWORK_RESULT_HOME_UP_MBPS} Mbps ($(_network_mbps_to_mib_s "$NETWORK_RESULT_HOME_UP_MBPS") MiB/s)"
    else
      echo "[network] WARN: home test configured but mTLS client certificate/key are unavailable or invalid; skipping it." >&2
      NETWORK_RESULT_HOME_DOWN_CLASS=probe-failed NETWORK_RESULT_HOME_UP_CLASS=probe-failed
    fi
  else
    echo "[network] Home HTTPS test not configured; skipping secondary route check."
  fi

  if [[ "$home_ready" == true && "$NETWORK_RESULT_REPLACE_RECOMMENDED" != true ]] && { ! _network_num_ge "$NETWORK_RESULT_HOME_DOWN_MBPS" 0.01 || ! _network_num_ge "$NETWORK_RESULT_HOME_UP_MBPS" 0.01 || _network_num_lt "$NETWORK_RESULT_HOME_DOWN_MBPS" "$NETWORK_HOME_WARN_MBPS" || _network_num_lt "$NETWORK_RESULT_HOME_UP_MBPS" "$NETWORK_HOME_WARN_MBPS"; }; then
    NETWORK_RESULT_OVERALL=home-route-slow
  fi

  echo "[network] HF/CDN classification: ${NETWORK_RESULT_HF_CLASS}"
  [[ "${NETWORK_RESULT_HOME_ENABLED}" == true ]] && echo "[network] Home route classification: down=${NETWORK_RESULT_HOME_DOWN_CLASS} up=${NETWORK_RESULT_HOME_UP_CLASS}"
  echo "[network] Overall: ${NETWORK_RESULT_OVERALL}; replace_recommended=${NETWORK_RESULT_REPLACE_RECOMMENDED}"
  _network_write_json
  _network_send_warning
  _network_cleanup_home_client
  echo "[network] Result: ${NETWORK_LOG_FILE}"
  echo "=== Network qualification complete ==="
  echo ""
}

network_probe_startup_guarded() {
  local limit="${NETWORK_TEST_TOTAL_TIMEOUT_SECONDS:-45}"
  local helper_file="${BASH_SOURCE[0]}"
  [[ "$limit" =~ ^[1-9][0-9]*$ ]] || limit=45

  if ! command -v timeout >/dev/null 2>&1; then
    echo "[network] WARN: GNU timeout is unavailable; running probe with per-transfer limits only." >&2
    network_probe_startup || true
    return 0
  fi

  local rc=0
  timeout --kill-after=3s "${limit}s" \
    bash -c 'set +e; source "$1"; network_probe_startup; exit 0' _ "$helper_file" || rc=$?

  case "$rc" in
    0) return 0 ;;
    124|137) echo "[network] WARN: startup network qualification exceeded ${limit}s; killed it and continuing bootstrap." >&2 ;;
    *) echo "[network] WARN: startup network qualification exited rc=${rc}; continuing bootstrap." >&2 ;;
  esac
  return 0
}
