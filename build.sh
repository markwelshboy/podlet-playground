#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: ./build.sh [options]

Build/output:
  --builder <name>      Buildx builder (default: buildkit-scratch)
  --image <repo/name>  Image repository (default: markwelshboy/podlet-playground)
  --tag <tag>           Image tag (default: latest)
  --platform <plats>   Default: linux/amd64
  --load               Load into the normal local Docker daemon instead of pushing
  --load-test          Stream the image directly into the disposable docker-test daemon
  --no-push            Build/cache only; do not push or load
  --no-cache           Disable Docker build cache
  --prune-hard         Prune all cache from the selected Buildx builder first

Metadata/build args:
  --image-version <v>  Default: 0.1.0
  --build-date <iso>   Default: current UTC time
  --vcs-ref <sha>      Default: current git short SHA
  --build-arg K=V      Additional Docker build argument (repeatable)
  --dockerfile <path>  Default: Dockerfile

Environment:
  DOCKER_TEST_HOST     docker-test daemon endpoint
                       (default: unix:///run/docker-test/docker.sock)

Examples:
  ./build.sh
  ./build.sh --tag cuda13-test
  ./build.sh --load-test --tag cuda13-test
  ./build.sh --load --tag cuda13-test
  ./build.sh --no-push --tag cache-test
  ./build.sh --build-arg TORCH_VERSION=2.13.0+cu130 --load-test
USAGE
}

die() { echo "ERROR: $*" >&2; exit 1; }

BUILDER="${BUILDX_BUILDER:-buildkit-scratch}"
IMAGE="markwelshboy/podlet-playground"
TAG="latest"
DOCKERFILE="Dockerfile"
PLATFORM="linux/amd64"
PUSH=true
LOAD=false
LOAD_TEST=false
NO_CACHE=false
PRUNE_HARD=false
IMAGE_VERSION="0.1.0"
BUILD_DATE=""
VCS_REF=""
TEST_DOCKER_HOST="${DOCKER_TEST_HOST:-unix:///run/docker-test/docker.sock}"
EXTRA_BUILD_ARGS=()

while (($#)); do
  case "$1" in
    --builder) [[ -n "${2:-}" ]] || die "--builder requires a value"; BUILDER="$2"; shift 2 ;;
    --image) [[ -n "${2:-}" ]] || die "--image requires a value"; IMAGE="$2"; shift 2 ;;
    --tag) [[ -n "${2:-}" ]] || die "--tag requires a value"; TAG="$2"; shift 2 ;;
    --platform) [[ -n "${2:-}" ]] || die "--platform requires a value"; PLATFORM="$2"; shift 2 ;;
    --load) LOAD=true; LOAD_TEST=false; PUSH=false; shift ;;
    --load-test) LOAD_TEST=true; LOAD=false; PUSH=false; shift ;;
    --no-push) PUSH=false; LOAD=false; LOAD_TEST=false; shift ;;
    --no-cache) NO_CACHE=true; shift ;;
    --prune-hard) PRUNE_HARD=true; shift ;;
    --dockerfile) [[ -n "${2:-}" ]] || die "--dockerfile requires a path"; DOCKERFILE="$2"; shift 2 ;;
    --image-version) [[ -n "${2:-}" ]] || die "--image-version requires a value"; IMAGE_VERSION="$2"; shift 2 ;;
    --build-date) [[ -n "${2:-}" ]] || die "--build-date requires a value"; BUILD_DATE="$2"; shift 2 ;;
    --vcs-ref) [[ -n "${2:-}" ]] || die "--vcs-ref requires a value"; VCS_REF="$2"; shift 2 ;;
    --build-arg) [[ -n "${2:-}" ]] || die "--build-arg requires KEY=VALUE"; EXTRA_BUILD_ARGS+=(--build-arg "$2"); shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown option: $1" ;;
  esac
done

command -v docker >/dev/null || die "docker not found"
docker info >/dev/null 2>&1 || die "Docker is not accessible"
docker buildx version >/dev/null 2>&1 || die "docker buildx not available"
docker buildx inspect "$BUILDER" >/dev/null 2>&1 || die "Buildx builder '$BUILDER' not found"
[[ -f "$DOCKERFILE" ]] || die "Dockerfile not found: $DOCKERFILE"

if [[ "$PLATFORM" == *,* ]] && { $LOAD || $LOAD_TEST; }; then
  die "--load and --load-test support only one platform"
fi

if $LOAD_TEST; then
  docker --host "$TEST_DOCKER_HOST" info >/dev/null 2>&1 \
    || die "docker-test daemon is not accessible at '$TEST_DOCKER_HOST'"
fi

BUILD_DATE="${BUILD_DATE:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
if [[ -z "$VCS_REF" ]]; then
  VCS_REF="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
fi

if $PRUNE_HARD; then
  docker buildx prune --builder "$BUILDER" --all --force
fi

args=(
  --builder "$BUILDER"
  --file "$DOCKERFILE"
  --platform "$PLATFORM"
  --tag "$IMAGE:$TAG"
  --build-arg "BUILD_DATE=$BUILD_DATE"
  --build-arg "VCS_REF=$VCS_REF"
  --build-arg "IMAGE_VERSION=$IMAGE_VERSION"
)

args+=("${EXTRA_BUILD_ARGS[@]}")
$NO_CACHE && args+=(--no-cache)

if $PUSH; then
  args+=(--push)
elif $LOAD; then
  args+=(--load)
fi

cat <<EOF
== Podlet Playground build ==
Image           : $IMAGE:$TAG
Builder         : $BUILDER
Platform        : $PLATFORM
Push            : $PUSH
Load normal     : $LOAD
Load docker-test: $LOAD_TEST
Test Docker host: $TEST_DOCKER_HOST
Version         : $IMAGE_VERSION
VCS ref         : $VCS_REF
Build date      : $BUILD_DATE
Dockerfile      : $DOCKERFILE
EOF

if $LOAD_TEST; then
  # Keep all build/cache work in the selected Buildx builder, but stream the
  # completed image directly into the isolated docker-test daemon. This avoids
  # importing large image layers into the normal /var/lib/docker store.
  load_err="$(mktemp)"
  trap 'rm -f "$load_err"' EXIT

  set +e
  docker buildx build "${args[@]}" --output type=docker,dest=- . \
    | docker --host "$TEST_DOCKER_HOST" load 2>"$load_err"
  pipe_status=("${PIPESTATUS[@]}")
  set -e

  build_status="${pipe_status[0]:-1}"
  load_status="${pipe_status[1]:-1}"

  if (( build_status != 0 )); then
    exit "$build_status"
  fi
  if (( load_status != 0 )); then
    cat "$load_err" >&2
    die "docker-test failed to load the completed image stream"
  fi

  rm -f "$load_err"
  trap - EXIT
  docker --host "$TEST_DOCKER_HOST" image inspect "$IMAGE:$TAG" >/dev/null
  echo "Loaded $IMAGE:$TAG into docker-test ($TEST_DOCKER_HOST)"
else
  docker buildx build "${args[@]}" .
fi

echo "Done: $IMAGE:$TAG"
