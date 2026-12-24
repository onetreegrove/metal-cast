#!/bin/bash
# Read actual v1.1.0 data and decoder in both directions, outside the user's Library.
set -euo pipefail
cd "$(dirname "$0")/.."
legacy=65cb312e12244a32439627fcbd9ae6788ca5ad5a
[[ "$(git rev-parse 'refs/tags/v1.1.0^{commit}')" == "$legacy" ]]
work=$(mktemp -d "${TMPDIR:-/tmp}/metalcast-upgrade.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
model=Sources/MetalCastApp/KeyMap/KeyMapModel.swift
git archive "$legacy" Resources/keymap "$model" | tar -xf - -C "$work"
cp -R "$work/Resources/keymap" "$work/upgraded"
cp "$work/upgraded/test.json" "$work/upgraded/custom.json"
cat > "$work/main.swift" <<'SWIFT'
import Foundation

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "json" }
precondition(files.count == 6)
for file in files {
    let map = try JSONDecoder().decode(KeyMapProfile.self, from: Data(contentsOf: file))
    print(file.lastPathComponent, map.keyMapNodes.count)
}
SWIFT
swiftc "$work/$model" "$work/main.swift" -o "$work/prior"
swiftc "$model" "$work/main.swift" -o "$work/current"
"$work/prior" "$work/upgraded" | LC_ALL=C sort > "$work/before"
"$work/current" "$work/upgraded" | LC_ALL=C sort > "$work/after"
cmp "$work/before" "$work/after"
ditto "$work/upgraded" "$work/rollback"
"$work/prior" "$work/rollback" | LC_ALL=C sort > "$work/restored"
cmp "$work/before" "$work/restored"
cat "$work/restored"
echo "v1.1.0 keymap upgrade and rollback passed"
