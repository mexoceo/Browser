#!/usr/bin/env bash
# Fonts are stored in this repo as base64 text (*.ttf.b64) so the whole
# source tree can be pushed as text. Decode them before building.
# NOTE: invoke as `bash scripts/decode-fonts.sh` — files pushed through
# the GitHub API do not keep the executable bit.
set -euo pipefail
cd "$(dirname "$0")/.."

PY="$(command -v python3 || command -v python || true)"
if [ -z "$PY" ]; then
  echo "python3/python not found, cannot decode fonts" >&2
  exit 1
fi

"$PY" - <<'PYEOF'
import base64
import glob
import os

# Reassemble split files (large fonts are stored as .b64.partNN chunks).
for first in sorted(glob.glob("crates/**/*.ttf.b64.part01", recursive=True) +
                    glob.glob("vendor/**/*.ttf.b64.part01", recursive=True)):
    base = first[: -len(".part01")]
    if not os.path.exists(base):
        parts = sorted(glob.glob(base + ".part*"))
        with open(base, "wb") as out:
            for part in parts:
                with open(part, "rb") as fh:
                    out.write(fh.read())

count = 0
for path in sorted(glob.glob("crates/**/*.ttf.b64", recursive=True) +
                   glob.glob("vendor/**/*.ttf.b64", recursive=True)):
    out_path = path[: -len(".b64")]
    if not os.path.exists(out_path):
        with open(path, "rb") as fh:
            data = base64.b64decode(fh.read())
        with open(out_path, "wb") as out:
            out.write(data)
        count += 1
print(f"decoded {count} font(s)")
PYEOF
