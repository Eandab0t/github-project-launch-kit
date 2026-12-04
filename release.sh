#!/usr/bin/env bash
# Build the release archives and checksums. No network, no publishing.
set -eu

root=$(cd "$(dirname "$0")" && pwd)
version=$(sed -n 's/^VERSION="\(.*\)"/\1/p' "$root/launch-kit.sh")
[ -n "$version" ] || { echo "release: VERSION missing from launch-kit.sh" >&2; exit 1; }
grep -q "Version = \"$version\"" "$root/launch-kit.ps1" ||
    { echo "release: PowerShell version does not match $version" >&2; exit 1; }
grep -q "$version" "$root/README.md" ||
    { echo "release: README does not name $version" >&2; exit 1; }

name="github-project-launch-kit-$version"
dist="$root/dist"
stage="$dist/$name"
rm -rf "$stage"
mkdir -p "$stage"
cp "$root/launch-kit.sh" "$root/launch-kit.ps1" "$root/README.md" "$stage/"
[ -f "$root/LICENSE" ] && cp "$root/LICENSE" "$stage/"

tar -czf "$dist/$name.tar.gz" -C "$dist" "$name"
if command -v zip >/dev/null 2>&1; then
    (cd "$dist" && zip -qr "$name.zip" "$name")
elif command -v powershell.exe >/dev/null 2>&1; then
    win_stage=$(cygpath -w "$stage" 2>/dev/null || printf '%s' "$stage")
    win_zip=$(cygpath -w "$dist/$name.zip" 2>/dev/null || printf '%s' "$dist/$name.zip")
    powershell.exe -NoProfile -Command \
        "Compress-Archive -Path '$win_stage' -DestinationPath '$win_zip' -Force"
else
    echo "release: zip unavailable; only the tar.gz was written" >&2
fi
rm -rf "$stage"

for file in "$dist/$name.tar.gz" "$dist/$name.zip"; do
    [ -f "$file" ] || continue
    if command -v sha256sum >/dev/null 2>&1; then
        (cd "$dist" && sha256sum "${file##*/}" >"${file##*/}.sha256")
    elif command -v shasum >/dev/null 2>&1; then
        (cd "$dist" && shasum -a 256 "${file##*/}" >"${file##*/}.sha256")
    fi
done

ls -l "$dist/$name"* 2>/dev/null
