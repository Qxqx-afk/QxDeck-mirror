#!/usr/bin/env bash
set -euo pipefail

# Check the system image without launching services or selecting a storage disk.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PYTHON_BIN="${VENV_DIR:-/root/venvs/comfyui}/bin/python"

bash -n /root/startup.sh
cmp "${SCRIPT_DIR}/startup.sh" /root/startup.sh
"${PYTHON_BIN}" -B - "${SCRIPT_DIR}/defaults.json" <<'PY'
import json
import os
import subprocess
import sys
from pathlib import Path

defaults = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
meta = json.loads(Path("/root/autodl-studio-image.json").read_text(encoding="utf-8"))
if (meta.get("image_type") != "universal" or meta.get("storage_selection") != "runtime"
        or {"storage_target", "storage_root", "models_dir"}.intersection(meta)):
    sys.exit("Expected a universal image with no fixed storage paths.")

marker = Path("/root/.qixideck-storage")
if marker.exists() or marker.is_symlink():
    sys.exit(f"Existing storage preference: {marker}. Use a clean instance before saving.")
for root in (Path("/root/qixideck-storage"), Path("/root/autodl-tmp")):
    for name in ("ComfyUI-models", "ComfyUI-runtime"):
        path = root / name
        if path.exists() or path.is_symlink():
            sys.exit(f"Existing runtime directory: {path}. Review its contents before saving.")

comfy = Path(meta["comfyui_dir"])
agent = Path(meta["agent_dir"])
for path in (comfy / "main.py", agent / "app/main.py", Path(meta["constraints_file"])):
    if not path.is_file() or not path.stat().st_size:
        sys.exit(f"Missing or empty file: {path}")
ref = subprocess.check_output(["git", "-C", str(comfy), "rev-parse", "HEAD"], text=True).strip()
expected = os.environ.get("COMFYUI_REF") or defaults["comfyUiRef"]
if ref != expected:
    sys.exit(f"Unexpected ComfyUI revision: {ref} (expected {expected})")
# Include ignored downloads, but allow configuration files shipped with ComfyUI.
extra = subprocess.check_output(["git", "-C", str(comfy), "ls-files", "--others", "-z", "--", "models/"])
if extra:
    first = os.fsdecode(extra.partition(b"\0")[0])
    sys.exit(f"Review additional model directory content before saving: {first}")

sys.path.insert(0, str(agent))
import torch, torchvision, torchaudio, uvicorn
import accelerate, librosa, soundfile, transformers
from app.main import app

print(f"Python {sys.version.split()[0]}, torch {torch.__version__}, CUDA {torch.version.cuda}")
print(f"ComfyUI {ref}, agent {app.version}")
print(f"[verify_base] PASS: universal image {meta['image_version']}, no storage selected.")
PY
