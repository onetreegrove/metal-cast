#!/bin/bash
# Validation only. This workflow cannot create tags or replace release assets.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/version.sh
metalcast_version "${1:-}"
tag="v$VERSION"
[[ "${GITHUB_REF:-}" == "refs/tags/$tag" ]] || { echo "Select tag $tag" >&2; exit 1; }
revision=$(git rev-parse --verify "refs/tags/$tag^{commit}")
[[ "$revision" == "${GITHUB_SHA:?}" && "$revision" == "$(git rev-parse HEAD)" ]] \
    || { echo "Tag and checkout must match GITHUB_SHA" >&2; exit 1; }
git diff --quiet HEAD --
remote=$(git ls-remote --exit-code origin "refs/tags/$tag" "refs/tags/$tag^{}")
[[ "$(echo "$remote" | tail -1 | cut -f1)" == "$revision" ]] \
    || { echo "Remote tag changed" >&2; exit 1; }

# Query failure is fatal, even when there is no matching release in earlier pages.
tags=$(gh api --paginate "repos/${GITHUB_REPOSITORY:?}/releases?per_page=100" --jq '.[].tag_name')
if grep -Fxq -e "$tag" -e "$VERSION" <<< "$tags"; then
    echo "Version already released: $tag" >&2
    exit 1
fi
echo "Verified $tag at $revision"
