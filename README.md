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
/opt/venv                 baked default Python environment
/workspace                persistent/job workspace
/workspace/jobs           convenient clone/work tree
/workspace/.cache         HF/Torch/general cache root
/workspace/logs           logs
```

The container starts `sshd` and then runs its Docker command. The default command is `sleep infinity`, so a normal pod simply stays up for SSH/terminal work. If the platform supplies a different command, it is executed after SSH is available.

RunPod's `PUBLIC_KEY` and explicit `SSH_PUBLIC_KEY` values are accepted for root key authentication. Common RunPod/Hugging Face/Git/W&B/AWS/token variables are persisted into a root-only environment file so they remain available in later SSH shells.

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
- `pod-runtime` bootstrap (it is currently ComfyUI-oriented)
- browser/X11/XFCE/noVNC targets
- Jupyter or a file browser service
- model downloads
- SageAttention / FlashAttention builds
- project-specific repositories
- a globally enforced `pip.conf` / constraints stack

Those can be layered into a derivative image or installed per workload without changing the neutral base.
