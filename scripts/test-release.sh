#!/bin/bash
# Only local Git fixtures, never contact GitHub or a real remote.
set -euo pipefail
cd "$(dirname "$0")/.."

# Validate the real checkout before switching to the synthetic tag fixtures.
source scripts/version.sh
metalcast_version "$(cat VERSION)"
if [[ "$(awk '/^## / { print $2; exit }' CHANGELOG.md)" != "$VERSION" ]]; then
    echo "First changelog entry must match VERSION ($VERSION)" >&2
    exit 1
fi
project=https://github.com/onetreegrove/metal-cast
grep -Fq "]($project/releases)" README.md || { echo "Missing GitHub Releases index" >&2; exit 1; }
if grep -Fq "$project/releases/latest" README.md; then
    echo "README must also work when no stable release is published" >&2
    exit 1
fi
for removed in v1.1.0 v1.2.0-rc.1; do
    if grep -Fn -e "$project/releases/tag/$removed)" -e "$project/releases/download/$removed/" \
            -e "$project/blob/$removed/" -e "$project/compare/$removed..." -e "...$removed)" \
            README.md CHANGELOG.md docs/RELEASE.md; then
        echo "Documentation links to a removed version: $removed" >&2
        exit 1
    fi
done
echo "Version and release links verified for $VERSION"

work=$(mktemp -d "${TMPDIR:-/tmp}/metalcast-release.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/scripts" "$work/bin"
cp scripts/{check-release,version,verify-package}.sh "$work/scripts/"
cp build_app.sh "$work/"
cd "$work"
export PATH="$work/bin:$PATH" GITHUB_REPOSITORY=local/test
cat > bin/gh <<'SH'
#!/bin/bash
[[ "$1" == api && "$2" == --paginate ]] || exit 2
echo "${EXISTING:-}"
exit "${API_STATUS:-0}"
SH
chmod +x bin/gh
git init -q
git remote add origin "$work"
git config user.name Fixture
git config user.email fixture@example.invalid
git config commit.gpgSign false
git config tag.gpgSign false
reject() {
    if "$@" > "$work/failure.log" 2>&1; then
        echo "Unexpected success: $*" >&2
        exit 1
    fi
    echo "Rejected $*"
}
echo 1.0.0-rc.1 > VERSION
git add VERSION
git commit -qm candidate
export GITHUB_REF=refs/tags/v1.0.0-rc.1 GITHUB_SHA="$(git rev-parse HEAD)"
# Historical upgrades need no tags. A release candidate still requires its own tag.
reject bash scripts/check-release.sh v1.0.0-rc.1
git tag -a v1.0.0-rc.1 -m test
bash scripts/check-release.sh v1.0.0-rc.1
reject bash build_app.sh --package
grep -Fq 'Expected x.y.z' failure.log
for version in '' 1.1.0 1.0.0 1.0.0-rc.0 1.0.0-rc.256 '1.0.0$(exit 0)' '../1.0.0'; do
    reject bash scripts/check-release.sh "$version"
done
GITHUB_REF=refs/heads/main reject bash scripts/check-release.sh 1.0.0-rc.1
GITHUB_SHA=bad reject bash scripts/check-release.sh 1.0.0-rc.1
EXISTING=v1.0.0-rc.1 reject bash scripts/check-release.sh 1.0.0-rc.1
API_STATUS=1 reject bash scripts/check-release.sh 1.0.0-rc.1
echo 1.0.0 > VERSION
git commit -qam stable
git tag -a v1.0.0 -m "First release"
export GITHUB_REF=refs/tags/v1.0.0 GITHUB_SHA="$(git rev-parse HEAD)"
bash scripts/check-release.sh 1.0.0
EXISTING=v1.0.0 reject bash scripts/check-release.sh 1.0.0
git commit --allow-empty -qm different
reject bash scripts/check-release.sh 1.0.0
# Bad hashes must fail before any archive is mounted or exposed as an artifact.
mkdir output
for suffix in dmg zip; do echo "fixture" > "output/MetalCast-1.0.0-macOS-Universal.$suffix"; done
(cd output && shasum -a 256 *.dmg *.zip > SHA256SUMS.txt)
echo "changed" >> output/MetalCast-1.0.0-macOS-Universal.zip
cat > bin/hdiutil <<'SH'
#!/bin/bash
touch reached-mount
exit 1
SH
chmod +x bin/hdiutil
reject bash scripts/verify-package.sh 1.0.0 "$GITHUB_SHA"
[[ ! -e output/reached-mount ]]
echo "Release guard tests passed"
