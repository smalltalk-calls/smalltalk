#!/bin/sh
# Builds the image from the archives of a release, one part per processor, and sends it to a registry.
# Usage: build-image.sh <directory with the archives> <image> <version>
#   build-image.sh release ghcr.io/smalltalk-calls/smalltalk v1.0.0
set -eu
archives=$1
image=$2
version=$3

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
parts=
for archive in "$archives"/smalltalk-linux-*.tar.gz; do
  arch=${archive##*/smalltalk-linux-}
  arch=${arch%.tar.gz}
  mkdir "$work/$arch"
  tar xzf "$archive" -C "$work/$arch"
  docker buildx build --quiet --push --provenance=false --platform "linux/$arch" \
    --tag "$image:$version-$arch" "$work/$arch/smalltalk"
  parts="$parts $image:$version-$arch"
done

# A trial version, for example v1.0.0-rc1, does not come to those who have not asked for it.
latest="--tag $image:latest"
case "$version" in *-*) latest= ;; esac
# shellcheck disable=SC2086
docker buildx imagetools create --tag "$image:$version" $latest $parts
