#!/usr/bin/env bash
# Print the version of this image, for the upstream-tag workflow
# (visibilityspots/github-workflows). It names the release tag v<version>-<N> after it.
#
#   .github/upstream-bump.sh --current  print IMAGE_VERSION from the Dockerfile, change nothing
#
# Unlike the other dockerfile-* repos there is no upstream to follow: IMAGE_VERSION is this
# image's own semver and is raised by hand in a PR. There is no bump mode on purpose; the
# upstream-watch workflow is not used here.
set -euo pipefail

version=$(sed -n 's/^ARG IMAGE_VERSION=//p' Dockerfile | head -n 1)
[[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || { echo "cannot read ARG IMAGE_VERSION from Dockerfile" >&2; exit 2; }

[ "${1:-}" = --current ] || { echo "usage: $0 --current" >&2; exit 2; }
echo "$version"
