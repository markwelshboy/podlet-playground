#!/usr/bin/env bash
set -euo pipefail

log() { printf '[podlet] %s\n' "$*"; }

umask 0022
mkdir -p /workspace /workspace/jobs /workspace/logs /run/sshd /root/.ssh /root/.secrets
chmod 700 /root/.ssh /root/.secrets

# Generic operational helpers: network qualification, disk watch, pod nag and
# Telegram support. These are image-local and contain no ComfyUI assumptions.
# shellcheck source=/dev/null
source /usr/local/lib/podlet-ops.sh
# Pod/session clock overrides the host-kernel uptime summary used by the generic
# helpers. Source it immediately so provisioning time counts toward pod age.
# shellcheck source=/dev/null
source /usr/local/lib/podlet-session.sh

: "${TELEGRAM_NAME:=podlet playground}"
export TELEGRAM_NAME
# Best-effort lifecycle marker. tg() is guaranteed to exist because podlet-ops
# is sourced above, and it is a no-op when Telegram credentials are absent.
tg "▶️ Starting bootstrap of ${TELEGRAM_NAME} session" || true

# Preserve useful template/runtime variables for later SSH shells. This mirrors
# the useful part of pod-runtime without pulling in any ComfyUI assumptions.
SESSION_ENV=/root/.secrets/env.current
PERSIST_GLOBS=(
  'RUNPOD_*' 'HF_*' 'HUGGING_FACE_*' 'WANDB_*' 'GIT_*' 'AWS_*'
  'TELEGRAM_*' 'NETWORK_*' 'POD_DISK_*' 'POD_NAG_*'
  'POD_SESSION_*' 'POD_TIMEZONE'
  '*_TOKEN' '*_KEY' '*_SECRET' '*_URL'
)

mapfile -d '' -t env_names < <(env -0 | sed -z 's/=.*//')
persist_names=()
for name in "${env_names[@]}"; do
  [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
  for glob in "${PERSIST_GLOBS[@]}"; do
    if [[ "$name" == $glob ]]; then
      persist_names+=("$name")
      break
    fi
  done
done

if ((${#persist_names[@]})); then
  mapfile -t persist_names < <(printf '%s\n' "${persist_names[@]}" | awk '!seen[$0]++' | sort)
  umask 077
  {
    printf '# Generated %s\n' "$(date -Is)"
    for name in "${persist_names[@]}"; do
      [[ ${!name+x} ]] || continue
      printf 'export %s=%q\n' "$name" "${!name}"
    done
  } > "$SESSION_ENV"
  chmod 600 "$SESSION_ENV"
fi
umask 0022

# RunPod exposes account/template SSH keys through PUBLIC_KEY and also supports
# SSH_PUBLIC_KEY as an explicit per-pod override. Accept both. An empty key set
# is valid for local/non-SSH smoke tests and must not trip set -e/pipefail.
{
  if [[ -n "${PUBLIC_KEY:-}" ]]; then printf '%s\n' "$PUBLIC_KEY"; fi
  if [[ -n "${SSH_PUBLIC_KEY:-}" ]]; then printf '%s\n' "$SSH_PUBLIC_KEY"; fi
  true
} | sed '/^[[:space:]]*$/d' | awk '!seen[$0]++' > /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys

cat > /etc/ssh/sshd_config.d/99-podlet.conf <<'SSHD'
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
X11Forwarding no
AllowTcpForwarding yes
GatewayPorts no
ClientAliveInterval 60
ClientAliveCountMax 5
SSHD

ssh-keygen -A >/dev/null 2>&1 || true
/usr/sbin/sshd
log "ssh=ready"

# Match pod-runtime ordering: SSH is the recovery path, so network qualification
# runs only after sshd is available. The helper has a hard outer wall-clock
# ceiling and never aborts startup.
network_probe_startup_guarded || true

log "image=${IMAGE_VERSION:-dev} cuda=${CUDA_VERSION:-unknown} python=$(python --version 2>&1)"
python - <<'PY'
import torch
print(f"[podlet] torch={torch.__version__} torch_cuda={torch.version.cuda} cuda_available={torch.cuda.is_available()}")
if torch.cuda.is_available():
    print(f"[podlet] gpu_count={torch.cuda.device_count()} gpu0={torch.cuda.get_device_name(0)}")
PY

if command -v nvidia-smi >/dev/null 2>&1; then
  nvidia-smi --query-gpu=index,name,memory.total,driver_version --format=csv,noheader || true
fi

# Start the same best-effort lifecycle monitors used by pod-runtime, but with
# generic paths/summaries. They remain children of the container and disappear
# automatically when the container exits.
disk_watch_start --path / --log /workspace/logs/disk_watch.log || true
pod_nag --interval "${POD_NAG_INTERVAL:-3600}" || true

log "workspace=/workspace venv=${VENV:-/opt/venv} session_age=$(pod_session_age_human) monitors=ready"

if (($# == 0)); then
  set -- sleep infinity
fi
exec "$@"
