#!/usr/bin/env bash
# Build ai-station-install-pack.zip for GitHub Releases.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$ROOT/release-output}"
PACK_REF="${2:-}"
STAMP="$(date -u +%Y%m%d)"
NAME="ai-station-install-pack"
ZIP_NAME="${NAME}-${STAMP}.zip"

if [[ -n "$PACK_REF" && ! "$PACK_REF" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ ]]; then
  echo "ERROR: expected a version tag in the form vYYYY.MM.DD" >&2
  exit 2
fi

SOURCE_COMMIT=""
git_root="$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null || true)"
if [[ "$git_root" == "$ROOT" ]] && git -C "$ROOT" diff --quiet HEAD --; then
  SOURCE_COMMIT="$(git -C "$ROOT" rev-parse --verify HEAD)"
fi
if [[ -n "$PACK_REF" ]]; then
  if [[ -z "$SOURCE_COMMIT" ]]; then
    echo "ERROR: a pinned install pack requires an unchanged Git checkout." >&2
    exit 2
  fi
  tag_commit="$(git -C "$ROOT" rev-parse --verify "refs/tags/$PACK_REF^{commit}" 2>/dev/null || true)"
  if [[ -n "$tag_commit" && "$tag_commit" != "$SOURCE_COMMIT" ]]; then
    echo "ERROR: the requested release tag points to a different commit." >&2
    exit 2
  fi
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
WORK_DIR="$(mktemp -d "$OUT_DIR/.install-pack.XXXXXX")"
trap 'rm -rf -- "$WORK_DIR"' EXIT
STAGE="$WORK_DIR/$NAME"
mkdir -p "$STAGE/install/windows" "$STAGE/install/linux" "$STAGE/AI Station"

cp -a "$ROOT/VERSION" "$ROOT/LICENSE" "$ROOT/NOTICE.md" "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/"
cp -a "$ROOT/install/README.md" "$ROOT/install/workstation-ports.json" "$STAGE/install/"
cp -a "$ROOT/install/windows/README.md" "$STAGE/install/windows/"
cp -a "$ROOT/install/linux/README.md" "$STAGE/install/linux/"
cp -a "$ROOT/install/windows/Install-AIStation.ps1" "$STAGE/install/windows/"
cp -a "$ROOT/install/linux/install-ai-station.sh" "$STAGE/install/linux/"
if [[ -n "$PACK_REF" ]]; then
  sed -i "s/\(AI_STATION_BRANCH:-\)main}/\1$PACK_REF}/" "$STAGE/install/linux/install-ai-station.sh"
  sed -i "s/else { \"main\" }/else { \"$PACK_REF\" }/" "$STAGE/install/windows/Install-AIStation.ps1"
  grep -Fq "AI_STATION_BRANCH:-$PACK_REF" "$STAGE/install/linux/install-ai-station.sh"
  grep -Fq "else { \"$PACK_REF\" }" "$STAGE/install/windows/Install-AIStation.ps1"
  printf '%s\n' "$PACK_REF" > "$STAGE/RELEASE_REF"
fi
mkdir -p "$STAGE/install/linux/workstation"
for file in ai-station compose.yaml litellm.yaml models.json comfy.Dockerfile comfy.cuda.Dockerfile .dockerignore \
  desktop.py continue_tool.py speech.py speech.compose.yaml speech.Dockerfile hardware.py compose.cuda.yaml; do
  cp -a "$ROOT/install/linux/workstation/$file" "$STAGE/install/linux/workstation/"
done
chmod +x "$STAGE/install/linux/install-ai-station.sh"
cp -a "$ROOT/AI Station/AI Station.cmd" "$ROOT/AI Station/AI Station Manager.cmd" \
  "$ROOT/AI Station/README.md" "$STAGE/AI Station/"
cp -a "$ROOT/docs/INSTALLATION.md" "$STAGE/INSTALLATION.md"

python3 - "$STAGE" "$WORK_DIR/$ZIP_NAME" "$PACK_REF" "$SOURCE_COMMIT" <<'PY'
import hashlib
import json
import sys
import zipfile
from pathlib import Path

stage, output = map(Path, sys.argv[1:3])
payload = {
    path.relative_to(stage).as_posix(): path.read_bytes()
    for path in sorted(stage.rglob("*"))
    if path.is_file()
}
manifest = {
    "format_version": 1,
    "release_ref": sys.argv[3] or None,
    "source_commit": sys.argv[4] or None,
    "sha256": {name: hashlib.sha256(data).hexdigest() for name, data in payload.items()},
}
payload["RELEASE.json"] = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode()
with zipfile.ZipFile(output, "w") as archive:
    for name in sorted(payload):
        member = zipfile.ZipInfo(f"{stage.name}/{name}")
        member.create_system = 3
        member.external_attr = (0o100755 if name.endswith(".sh") else 0o100644) << 16
        archive.writestr(member, payload[name], compress_type=zipfile.ZIP_DEFLATED)
PY

cp "$WORK_DIR/$ZIP_NAME" "$WORK_DIR/$NAME.zip"
(cd "$WORK_DIR" && sha256sum "$NAME.zip" > SHA256SUMS)
mv -f -- "$WORK_DIR/$ZIP_NAME" "$WORK_DIR/$NAME.zip" "$WORK_DIR/SHA256SUMS" "$OUT_DIR/"
echo "Wrote $OUT_DIR/$ZIP_NAME"
echo "Wrote $OUT_DIR/$NAME.zip"
echo "Wrote $OUT_DIR/SHA256SUMS"
ls -lh "$OUT_DIR/$NAME.zip"
