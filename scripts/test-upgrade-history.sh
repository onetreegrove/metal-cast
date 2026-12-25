#!/bin/bash
# Give the real upgrade script an isolated Git database, without changing any refs in the checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/metalcast-history.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
git init --quiet --bare "$work/history.git"

# A missing baseline must fail explicitly, never fall back to today's decoder or presets.
if GIT_DIR="$work/history.git" bash scripts/test-upgrade.sh > "$work/missing" 2>&1; then
    echo "Upgrade test unexpectedly passed without historical objects" >&2
    exit 1
fi
grep -Fq 'Missing v1.1.0 upgrade baseline commit' "$work/missing" || { cat "$work/missing" >&2; exit 1; }

# Expose only the checkout's objects. Its tags and branches remain invisible.
objects=$(git rev-parse --path-format=absolute --git-path objects)
if ! GIT_DIR="$work/history.git" GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects" \
        bash scripts/test-upgrade.sh > "$work/result" 2>&1; then
    cat "$work/result" >&2
    exit 1
fi
cat "$work/result"
if grep -Eq 'fatal:|refs/tags/' "$work/result"; then
    echo "Unexpected Git error or tag lookup during upgrade" >&2
    exit 1
fi
grep -Fq 'v1.1.0 keymap upgrade and rollback passed' "$work/result"
