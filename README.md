# podlet-playground

A general-purpose, **headless CUDA GPU pod** for RunPod/Vast-style workloads.

The intent is the useful lower half of `comfyui-inference-headless-to-desktop` without any ComfyUI, browser, desktop, workflow, model-manifest, or custom-node assumptions. It is a base you can SSH into, clone a repo, create a project venv, and run arbitrary GPU jobs such as `seedvr2-tile`.

## Baseline

- Ubuntu 24.04
- NVIDIA CUDA 13.0.2 + cuDNN development image
- Python 3.12 in `/opt/venv`
- PyTorch 2.13.0 + CUDA 13.0 wheels
- torchvision 0.28.0
- Modern ML/Hugging Face baseline (`transformers`, `diffusers`, `accelerate`, `peft`, `safetensors`, etc.)
- NumPy/SciPy/OpenCV/Pillow/einops
- `uv` for fast project-specific environments
- ffmpeg
- Git + Git LFS
- build-essential / CMake / Ninja / ccache
- SSH server and common Linux/network diagnostics
- tmux, htop, nvtop, jq, aria2, rsync, vim/nano

There is intentionally **no global pip constraint file**. The baked `/opt/venv` is a convenient default, not a prison: a workload can create its own environment with whatever torch/dependency combination it needs.

## Why CUDA 13.0.2 instead of the newest CUDA 13.x image?

The default PyTorch wheels are `cu130`. Keeping the CUDA development toolkit in the image on the same 13.0 family avoids needless minor-version mismatch when a project compiles CUDA/PyTorch extensions. The base image can still be overridden at build time with `CUDA_IMAGE=...`.

## Build

The build flow deliberately mirrors the buildx style used by the other large pod images. The default builder is `buildkit-scratch` (override with `--builder` or `BUILDX_BUILDER`).

```bash
chmod +x build.sh
./build.sh
```

By default this builds `linux/amd64` and pushes:

```text
markwelshboy/podlet-playground:latest
```

Load into the normal local Docker daemon:

```bash
./build.sh --load --tag cuda13-test
```

For large-image testing, stream the completed image directly from the same BuildKit builder/cache into the disposable `docker-test` daemon:

```bash
./build.sh --load-test --tag cuda13-test
```

`--load-test` defaults to:

```text
DOCKER_TEST_HOST=unix:///run/docker-test/docker.sock
```

Override it when necessary:

```bash
DOCKER_TEST_HOST=unix:///some/other/docker.sock \
  ./build.sh --load-test --tag cuda13-test
```

Build and populate the selected builder's cache without pushing or loading an image:

```bash
./build.sh --no-push --tag cache-test
```

Use a different builder explicitly:

```bash
./build.sh --builder buildkit-scratch --load-test --tag cuda13-test
```

Override a Docker build argument:

```bash
./build.sh \
  --build-arg CUDA_IMAGE=nvidia/cuda:13.0.2-cudnn-devel-ubuntu24.04 \
  --build-arg TORCH_VERSION=2.13.0+cu130 \
  --load-test
```

The output mode does not select a different BuildKit cache. `--push`, `--load`, `--load-test`, and `--no-push` all use the selected `--builder`; they differ only in what happens to the completed image. This means an image can be built into `docker-test`, rebuilt from cache, and then pushed without reconstructing the expensive CUDA/Python layers.

## Runtime layout

```text
/opt/venv                              baked default Python environment
/workspace                             persistent/job workspace
/workspace/jobs                        convenient clone/work tree
/workspace/.cache                      HF/Torch/general cache root
/workspace/logs                        logs
/workspace/logs/network_probe.json     startup network qualification result
/workspace/logs/disk_watch.log         disk watcher state changes
```

The container starts `sshd` before doing any network qualification. The default Docker command is `sleep infinity`, so a normal pod simply stays up for SSH/terminal work. If the platform supplies a different command, it is executed after SSH, qualification and lifecycle monitors are available.

RunPod's `PUBLIC_KEY` and explicit `SSH_PUBLIC_KEY` values are accepted for root key authentication. Common RunPod/Hugging Face/Git/W&B/AWS/Telegram/network-monitor variables are persisted into a root-only environment file so they remain available in later SSH shells.

## Startup qualification and pod monitors

The generic image carries the useful operational pieces from `pod-runtime` without importing the ComfyUI runtime itself. Startup ordering is:

```text
pod session clock
  -> sshd
  -> guarded network qualification
  -> GPU/runtime summary
  -> disk watcher
  -> hourly pod nag
  -> container command
```

All three operational helpers are best-effort: a network test, Telegram failure, disk watcher failure, or nag failure does not abort startup.

### Pod session clock

Runtime notifications use the **pod session lifetime**, not host/kernel uptime. GPU pods can run inside workers whose kernel has been up for days or weeks before the pod is created, so kernel uptime is not useful for deciding how long this pod has been running or costing money.

The session boundary is captured near the beginning of `podlet-init` before network qualification or user work. The same variable names as `pod-runtime/helpers_session.sh` are used:

```text
POD_SESSION_STARTED_AT_EPOCH
POD_SESSION_STARTED_AT
POD_TIMEZONE=America/Los_Angeles
```

`POD_TIMEZONE` is also exported as `TZ`, so timestamps follow PDT/PST automatically by default. A launcher can pre-set `POD_SESSION_STARTED_AT_EPOCH` if it needs to define an earlier session boundary explicitly.

`pod_usage_summary`, `disk_watch`, and `pod_nag` therefore report output such as:

```text
Host:          abc123
Time:          2026-08-26 10:30:00 PDT
Session start: 2026-08-26 09:12:04 PDT
Session age:   1h 17m
root:          12% used, 86G free
workspace:     12% used, 86G free
```

The session variables are persisted into `/root/.secrets/env.current`, so later SSH logins keep the original pod-start clock rather than resetting it at login time.

### Network qualification

The primary test is the same Hugging Face CDN throughput probe used by `pod-runtime`. It uses parallel bounded `curl` transfers, optionally retests a slow first result, writes a JSON result, and can send a Telegram warning. A hard outer timeout protects startup even if a child transfer misbehaves.

Useful environment variables include:

```text
NETWORK_TEST_ENABLE=true
NETWORK_TEST_TOTAL_TIMEOUT_SECONDS=45
NETWORK_HF_TEST_ENABLE=true
NETWORK_HF_TEST_URL=https://aws.cdn.hf.co/fast/5gb
NETWORK_HF_STREAMS=8
NETWORK_HF_STREAM_BYTES=268435456
NETWORK_HF_TIMEOUT_SECONDS=10
NETWORK_HF_WARN_MBPS=100
NETWORK_HF_CRITICAL_MBPS=50
NETWORK_HF_RETEST_ON_WARN=true
NETWORK_HF_RETEST_DELAY_SECONDS=2
NETWORK_LOG_FILE=/workspace/logs/network_probe.json
```

The optional direct home-route mTLS test is retained too. It remains disabled automatically unless a home test URL is configured:

```text
NETWORK_HOME_TEST_ENABLE=auto
NETWORK_HOME_TEST_URL=
NETWORK_HOME_CLIENT_CERT_B64=
NETWORK_HOME_CLIENT_KEY_B64=
NETWORK_HOME_STREAMS=1
NETWORK_HOME_TEST_BYTES=536870912
NETWORK_HOME_TIMEOUT_SECONDS=6
NETWORK_HOME_WARN_MBPS=25
NETWORK_HOME_CRITICAL_MBPS=10
```

### Disk watcher

The root filesystem is watched from startup:

```bash
disk_watch_start --path / --log /workspace/logs/disk_watch.log
```

Defaults match `pod-runtime`:

```text
POD_DISK_WARN=85
POD_DISK_CRIT=92
POD_DISK_INTERVAL=10
```

The watcher logs only state changes and sends optional Telegram alerts for WARN, CRIT and recovery to OK.

### Pod nag

An hourly reminder is started by default:

```bash
pod_nag --interval 3600
```

Override the cadence with:

```text
POD_NAG_INTERVAL=3600
```

Telegram delivery is enabled when both are present:

```text
TELEGRAM_BOT_TOKEN
TELEGRAM_CHAT_ID
```

The nag's `Session age` is measured from pod startup rather than host/kernel boot.

The operational functions are sourced into root's interactive shell as well, so they can be run or stopped manually:

```bash
pod_usage_summary
pod_session_age_human
network_probe_startup_guarded

disk_watch_stop
disk_watch_start --path / --warn 85 --crit 92 --interval 10 --log /workspace/logs/disk_watch.log

pod_nag_stop
pod_nag --interval 3600
```

## Using the baked environment

`/opt/venv/bin` is already first on `PATH`:

```bash
python --version
python -c 'import torch; print(torch.__version__, torch.version.cuda, torch.cuda.is_available())'
nvidia-smi
```

For a quick experiment, install into the default environment:

```bash
pip install some-package
```

For a repo with its own dependency worldview, prefer a project venv:

```bash
cd /workspace/jobs
git clone https://github.com/example/project.git
cd project
uv venv .venv --python 3.12
source .venv/bin/activate
uv pip install -r requirements.txt
```

## SeedVR2 example

```bash
cd /workspace/jobs
git clone https://github.com/markwelshboy/seedvr2-tile.git
cd seedvr2-tile
pip install -e .
seedvr2-tile setup --install-deps
```

The base already provides the major system/GPU pieces SeedVR2 needs; its setup remains responsible for the exact Numz backend dependencies so the playground image does not become SeedVR2-specific.

## Deliberately not included

- ComfyUI
- `pod-runtime` bootstrap (the generic operational helpers are image-local)
- browser/X11/XFCE/noVNC targets
- Jupyter or a file browser service
- model downloads
- SageAttention / FlashAttention builds
- project-specific repositories
- a globally enforced `pip.conf` / constraints stack

Those can be layered into a derivative image or installed per workload without changing the neutral base.
