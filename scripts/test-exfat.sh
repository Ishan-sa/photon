#!/bin/zsh
# Runs the test suite with an extra check on a scratch exFAT volume (like external SSDs).
set -e
dir=$(mktemp -d)
hdiutil create -size 40m -fs ExFAT -volname ISTEST -o "$dir/t.dmg" -quiet
hdiutil attach "$dir/t.dmg" -mountpoint "$dir/vol" -nobrowse -quiet
trap 'hdiutil detach "$dir/vol" -quiet; rm -rf "$dir"' EXIT
IS_EXFAT_DIR="$dir/vol" swift test "$@"
