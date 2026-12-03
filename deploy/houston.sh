#!/usr/bin/env bash
# Deploy Tickwhy to Houston (Nomad).
#
#   deploy/houston.sh staging         build + push the current commit, deploy to staging
#   deploy/houston.sh prod <tag>      deploy an image tag that passed staging to production
#
# Needs: Tailscale up, Vault login, NOMAD_ADDR/NOMAD_TOKEN set, `docker login docker.0xhub.sh`
# (see "Deploying to Houston" in README.md).
set -euo pipefail

REGISTRY=docker.0xhub.sh
PLATFORMS=linux/amd64,linux/arm64
export NOMAD_NAMESPACE=tickwhy
cd "$(dirname "$0")/.."

die() { echo "error: $*" >&2; exit 1; }

preflight() {
  [ -n "${NOMAD_ADDR:-}" ] && [ -n "${NOMAD_TOKEN:-}" ] || die "NOMAD_ADDR / NOMAD_TOKEN not set (bootstrap packet step 4d)"
  nomad status >/dev/null || die "can't reach Nomad (on the tailnet? token valid?)"
}

has_both_arches() {
  local manifest
  manifest=$(docker manifest inspect "$1" 2>/dev/null) || return 1
  grep -q '"architecture": "amd64"' <<<"$manifest" && grep -q '"architecture": "arm64"' <<<"$manifest"
}

build_and_push() {
  local tag=$1
  docker info >/dev/null 2>&1 || die "Docker isn't running"
  # Multi-arch builds need a docker-container builder (one-time setup).
  docker buildx inspect houston >/dev/null 2>&1 || docker buildx create --name houston --driver docker-container >/dev/null
  for component in api web; do
    local dir=backend
    [ "$component" = web ] && dir=frontend
    local image="$REGISTRY/tickwhy-$component:$tag"
    if has_both_arches "$image"; then
      echo "==> $image already in the registry, skipping build"
      continue
    fi
    echo "==> building $image ($PLATFORMS)"
    docker buildx build --builder houston --platform "$PLATFORMS" -t "$image" --push "$dir"
    has_both_arches "$image" || die "$image is missing an architecture"
  done
}

deploy() {
  local env=$1 tag=$2 suffix=""
  [ "$env" = staging ] && suffix="-staging"
  for component in api web; do
    local file="deploy/tickwhy-$component$suffix.nomad.hcl"
    nomad job validate -var "image_tag=$tag" "$file" >/dev/null
    echo "==> nomad job run $file (image_tag=$tag)"
    nomad job run -var "image_tag=$tag" "$file"
  done
}

case "${1:-}" in
  staging)
    git diff --quiet && git diff --cached --quiet || die "commit your changes first (the image tag is the git SHA)"
    tag=$(git rev-parse --short HEAD)
    preflight
    build_and_push "$tag"
    deploy staging "$tag"
    echo
    echo "Staging: https://tickwhy-staging.0xhub.sh  (tailnet only)"
    echo "Promote: deploy/houston.sh prod $tag"
    ;;
  prod)
    tag=${2:-}
    [ -n "$tag" ] || die "usage: deploy/houston.sh prod <tag>  (a tag that passed staging)"
    preflight
    for component in api web; do
      has_both_arches "$REGISTRY/tickwhy-$component:$tag" || die "$REGISTRY/tickwhy-$component:$tag not found; deploy it to staging first"
    done
    read -r -p "Deploy $tag to https://tickwhy.app? [y/N] " answer
    [ "$answer" = y ] || [ "$answer" = Y ] || die "cancelled"
    deploy prod "$tag"
    echo
    echo "Production: https://tickwhy.app"
    ;;
  *)
    echo "usage: deploy/houston.sh staging | prod <tag>" >&2
    exit 2
    ;;
esac
