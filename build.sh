#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: ./build.sh [options]

Options:
  --no-push              Build locally instead of pushing (implies --load)
  --load                 Load into local Docker instead of pushing
  --platform <platform>  Default: linux/amd64
  --no-cache             Disable build cache
  --prune                Prune stopped containers/dangling images before build
  --prune-hard           Also prune build cache before build
  --image <repo/name>    Default: markwelshboy/podlet-playground
  --tag <tag>            Default: latest
  --image-version <v>    Default: 0.1.0
  --build-date <iso>     Default: current UTC time
  --vcs-ref <sha>        Default: current git short SHA
  --build-arg K=V        Additional Docker build argument (repeatable)
  --dockerfile <path>    Default: Dockerfile
  -h, --help             Show this help

Examples:
  ./build.sh
  ./build.sh --load
  ./build.sh --tag cuda13-test --no-cache --load
  ./build.sh --build-arg TORCH_VERSION=2.13.0+cu130 --load
USAGE
}

die() { echo "ERROR: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

IMAGE="markwelshboy/podlet-playground"
TAG="latest"
DOCKERFILE="Dockerfile"
PLATFORM="linux/amd64"
PUSH=true
LOAD=false
NO_CACHE=false
PRUNE=false
PRUNE_HARD=false
IMAGE_VERSION="0.1.0"
BUILD_DATE=""
VCS_REF=""
EXTRA_BUILD_ARGS=()

while (($#)); do
  case "$1" in
    --no-push|--load) PUSH=false; LOAD=true; shift ;;
    --platform) [[ -n "${2:-}" ]] || die "--platform requires a value"; PLATFORM="$2"; shift 2 ;;
    --no-cache) NO_CACHE=true; shift ;;
    --prune) PRUNE=true; shift ;;
    --prune-hard) PRUNE_HARD=true; shift ;;
    --image) [[ -n "${2:-}" ]] || die "--image requires a value"; IMAGE="$2"; shift 2 ;;
    --tag) [[ -n "${2:-}" ]] || die "--tag requires a value"; TAG="$2"; shift 2 ;;
    --dockerfile) [[ -n "${2:-}" ]] || die "--dockerfile requires a path"; DOCKERFILE="$2"; shift 2 ;;
    --image-version) [[ -n "${2:-}" ]] || die "--image-version requires a value"; IMAGE_VERSION="$2"; shift 2 ;;
    --build-date) [[ -n "${2:-}" ]] || die "--build-date requires a value"; BUILD_DATE="$2"; shift 2 ;;
    --vcs-ref) [[ -n "${2:-}" ]] || die "--vcs-ref requires a value"; VCS_REF="$2"; shift 2 ;;
    --build-arg) [[ -n "${2:-}" ]] || die "--build-arg requires KEY=VALUE"; EXTRA_BUILD_ARGS+=(--build-arg "$2"); shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

have docker || die "docker not found"
DOCKER=(docker)
if ! docker info >/dev/null 2>&1; then
  have sudo || die "docker requires elevated privileges and sudo is unavailable"
  DOCKER=(sudo docker)
fi
"${DOCKER[@]}" buildx version >/dev/null 2>&1 || die "docker buildx not available"
[[ -f "$DOCKERFILE" ]] || die "Dockerfile not found: $DOCKERFILE"

if ! "${DOCKER[@]}" buildx inspect >/dev/null 2>&1; then
  "${DOCKER[@]}" buildx create --use --name podlet-builder >/dev/null
fi

BUILD_DATE="${BUILD_DATE:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
if [[ -z "$VCS_REF" ]]; then
  VCS_REF="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
fi

if $PRUNE_HARD; then
  "${DOCKER[@]}" system prune -af || true
  "${DOCKER[@]}" builder prune -af || true
elif $PRUNE; then
  "${DOCKER[@]}" container prune -f || true
  "${DOCKER[@]}" image prune -f || true
fi

args=(
  -f "$DOCKERFILE"
  --platform "$PLATFORM"
  -t "$IMAGE:$TAG"
  --build-arg "BUILD_DATE=$BUILD_DATE"
  --build-arg "VCS_REF=$VCS_REF"
  --build-arg "IMAGE_VERSION=$IMAGE_VERSION"
)

$NO_CACHE && args+=(--no-cache)
if $PUSH; then
  args+=(--push)
else
  args+=(--load)
fi

printf 'Image      : %s\n' "$IMAGE:$TAG"
printf 'Platform   : %s\n' "$PLATFORM"
printf 'Push       : %s\n' "$PUSH"
printf 'Version    : %s\n' "$IMAGE_VERSION"
printf 'Build date : %s\n' "$BUILD_DATE"
printf 'VCS ref    : %s\n' "$VCS_REF"

"${DOCKER[@]}" buildx build "${args[@]}" "${EXTRA_BUILD_ARGS[@]}" .

echo "Done: $IMAGE:$TAG"
