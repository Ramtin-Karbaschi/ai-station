#!/usr/bin/env bash
# Build the Linux workstation package from the checked-in release source.
set -Eeuo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output="${1:-$root/dist/linux}"
name=AIStation-Linux.tar.gz
inputs=(LICENSE NOTICE.md THIRD_PARTY_NOTICES.md VERSION install/workstation-ports.json install/README.md install/linux install/windows/README.md)

if ! git -C "$root" diff --quiet HEAD -- "${inputs[@]}"; then
    echo "Commit Linux package inputs before building from HEAD." >&2
    exit 1
fi
for required in VERSION install/workstation-ports.json install/linux/README.md install/linux/workstation/ai-station; do
    git -C "$root" cat-file -e "HEAD:$required"
done

mkdir -p -- "$output"
output="$(cd "$output" && pwd)"
stage="$(mktemp -d "$output/.linux-workstation.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
git -C "$root" archive --format=tar.gz --prefix=ai-station-linux/ \
    --output="$stage/$name" HEAD "${inputs[@]}"
(
    cd "$stage"
    sha256sum "$name" > "$name.sha256"
)
mv -f -- "$stage/$name" "$stage/$name.sha256" "$output/"
printf 'Wrote %s/%s and its SHA-256 file.\n' "$output" "$name"
