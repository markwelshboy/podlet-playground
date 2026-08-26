# syntax=docker/dockerfile:1.7

# Match the system CUDA toolkit to PyTorch's cu130 wheels so CUDA extensions
# compile against the same CUDA minor family as the baked torch stack.
ARG CUDA_IMAGE=nvidia/cuda:13.0.2-cudnn-devel-ubuntu24.04
FROM ${CUDA_IMAGE} AS runtime

ARG TORCH_INDEX="https://download.pytorch.org/whl/cu130"
ARG TORCH_VERSION="2.13.0+cu130"
ARG TORCHVISION_VERSION="0.28.0+cu130"

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_INPUT=1 \
    PIP_PREFER_BINARY=1 \
    VENV=/opt/venv \
    UV_CACHE_DIR=/workspace/.cache/uv \
    HF_HOME=/workspace/.cache/huggingface \
    TORCH_HOME=/workspace/.cache/torch \
    XDG_CACHE_HOME=/workspace/.cache

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
      python3.12 python3.12-dev python3.12-venv python3-pip \
      build-essential cmake ninja-build pkg-config ccache \
      git git-lfs curl wget ca-certificates aria2 rsync \
      ffmpeg \
      jq less vim nano tmux htop nvtop \
      unzip zip xz-utils zstd \
      openssh-client openssh-server \
      iproute2 iputils-ping net-tools dnsutils procps psmisc lsof pciutils \
      libgl1 libglib2.0-0 libsm6 libxext6 libxrender1 libsndfile1 \
    && mkdir -p /workspace/jobs /workspace/logs /workspace/.cache /run/sshd \
    && git lfs install --system \
    && python3.12 -m venv "${VENV}" \
    && rm -rf /var/lib/apt/lists/*

ENV PATH="${VENV}/bin:${PATH}"

RUN --mount=type=cache,target=/root/.cache/pip \
    python -m pip install --upgrade pip setuptools wheel uv

# Stable current PyTorch stack with official CUDA 13.0 wheels. Torchaudio is
# intentionally not baked: install it project-by-project when a workload needs
# it so this base does not force an audio stack onto unrelated jobs.
RUN --mount=type=cache,target=/root/.cache/pip \
    python -m pip install \
      --index-url "${TORCH_INDEX}" \
      "torch==${TORCH_VERSION}" \
      "torchvision==${TORCHVISION_VERSION}" \
    && python - <<'PY'
import torch, torchvision
print("torch:", torch.__version__)
print("torchvision:", torchvision.__version__)
print("torch CUDA:", torch.version.cuda)
PY

COPY requirements-base.txt /opt/requirements-base.txt
RUN --mount=type=cache,target=/root/.cache/pip \
    python -m pip install -r /opt/requirements-base.txt \
    && python -m pip check

# Make the baked venv and generic operational helpers available in interactive
# SSH shells too. The runtime env snapshot is root-only and preserves the
# original pod-session clock across later logins.
RUN cat >> /root/.bashrc <<'EOF'
export VIRTUAL_ENV="/opt/venv"
export PATH="/opt/venv/bin:$PATH"
[[ -r /root/.secrets/env.current ]] && source /root/.secrets/env.current
[[ -r /usr/local/lib/podlet-ops.sh ]] && source /usr/local/lib/podlet-ops.sh
[[ -r /usr/local/lib/podlet-session.sh ]] && source /usr/local/lib/podlet-session.sh
[[ $- == *i* ]] && cd /workspace 2>/dev/null || true
EOF

COPY src/podlet-ops.sh /usr/local/lib/podlet-ops.sh
COPY src/podlet-session.sh /usr/local/lib/podlet-session.sh
COPY src/podlet-init.sh /usr/local/bin/podlet-init
RUN chmod 0644 /usr/local/lib/podlet-ops.sh /usr/local/lib/podlet-session.sh \
    && chmod 0755 /usr/local/bin/podlet-init \
    && bash -n /usr/local/lib/podlet-ops.sh \
    && bash -n /usr/local/lib/podlet-session.sh \
    && bash -n /usr/local/bin/podlet-init

WORKDIR /workspace
EXPOSE 22

# Volatile build metadata belongs at the end of the Dockerfile. BUILD_DATE in
# particular changes on every invocation; using it before the expensive layers
# would invalidate their cache even when source and dependencies are unchanged.
ARG BUILD_DATE="unknown"
ARG VCS_REF="unknown"
ARG IMAGE_VERSION="0.1.0"
ENV IMAGE_VERSION=${IMAGE_VERSION}
LABEL org.opencontainers.image.title="podlet-playground" \
      org.opencontainers.image.description="General-purpose headless CUDA GPU pod for arbitrary ML/inference jobs" \
      org.opencontainers.image.source="https://github.com/markwelshboy/podlet-playground" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.version="${IMAGE_VERSION}"

ENTRYPOINT ["/usr/local/bin/podlet-init"]
CMD ["sleep", "infinity"]
