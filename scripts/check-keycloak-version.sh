#!/usr/bin/env bash
#
# Fails if keycloak.version in pom.xml differs from the Keycloak product version of the
# dbildungs-iam-keycloak base image. The image revision suffix (e.g. "-1" in 26.7.2-1) is ignored.
#
# Usage:
#   ./scripts/check-keycloak-version.sh <path-to-dbildungs-iam-keycloak-Dockerfile>

set -euo pipefail

die() { printf 'Error: %s\n' "$1" >&2; exit 1; }

[[ $# -eq 1 ]] || die "Usage: $(basename "$0") <path-to-dbildungs-iam-keycloak-Dockerfile>"
DOCKERFILE="$1"
POM="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/pom.xml"

[[ -f "$DOCKERFILE" ]] || die "Dockerfile '$DOCKERFILE' not found."

IMAGE_TAG=$(sed -nE 's#^FROM[[:space:]]+quay\.io/keycloak/keycloak:([^[:space:]]+).*#\1#p' "$DOCKERFILE" | head -n 1)
[[ -n "$IMAGE_TAG" ]] || die "No 'FROM quay.io/keycloak/keycloak:<tag>' line found in $DOCKERFILE."
IMAGE_VERSION="${IMAGE_TAG%-[0-9]*}"

POM_VERSION=$(sed -nE 's#.*<keycloak\.version>([^<]+)</keycloak\.version>.*#\1#p' "$POM" | head -n 1)
[[ -n "$POM_VERSION" ]] || die "No <keycloak.version> property found in $POM."

if [[ "$POM_VERSION" != "$IMAGE_VERSION" ]]; then
    die "pom.xml keycloak.version is $POM_VERSION, but dbildungs-iam-keycloak uses Keycloak $IMAGE_VERSION (image tag $IMAGE_TAG)."
fi
printf 'Keycloak version %s matches the dbildungs-iam-keycloak base image (%s).\n' "$POM_VERSION" "$IMAGE_TAG"
