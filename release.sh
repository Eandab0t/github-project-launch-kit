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
[ -f "$root/LICENSE" ] ||
    { echo "release: LICENSE missing from the repository" >&2; exit 1; }

name="github-project-launch-kit-$version"
dist="$root/dist"
stage="$dist/$name"
rm -rf "$stage"
rm -f "$dist/$name.tar.gz" "$dist/$name.zip" "$dist/$name.tar.gz.sha256" "$dist/$name.zip.sha256"
mkdir -p "$stage"
cp "$root/launch-kit.sh" "$root/launch-kit.ps1" "$root/README.md" "$root/LICENSE" "$stage/"

tar -czf "$dist/$name.tar.gz" -C "$dist" "$name"
if command -v zip >/dev/null 2>&1; then
    (cd "$dist" && zip -qr "$name.zip" "$name")
elif command -v powershell.exe >/dev/null 2>&1; then
    win_stage=$(cygpath -w "$stage" 2>/dev/null || printf '%s' "$stage")
    win_zip=$(cygpath -w "$dist/$name.zip" 2>/dev/null || printf '%s' "$dist/$name.zip")
    ps_script="$dist/.zip.ps1"
    cat >"$ps_script" <<'PS'
param([string]$Stage, [string]$Zip, [string]$Prefix)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = (Resolve-Path -LiteralPath $Stage).Path.TrimEnd('\', '/')
$zipFile = [IO.Compression.ZipFile]::Open($Zip, [IO.Compression.ZipArchiveMode]::Create)
try {
    Get-ChildItem -LiteralPath $root -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($root.Length + 1).Replace('\', '/')
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $zipFile, $_.FullName, "$Prefix/$rel", [IO.Compression.CompressionLevel]::Optimal)
    }
} finally { $zipFile.Dispose() }
PS
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$ps_script")" \
        -Stage "$win_stage" -Zip "$win_zip" -Prefix "$name"
    rm -f "$ps_script"
    [ -f "$dist/$name.zip" ] || { echo "release: zip was not created" >&2; exit 1; }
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
