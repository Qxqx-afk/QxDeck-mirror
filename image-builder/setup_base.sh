#!/usr/bin/env bash
set -euo pipefail

# AutoDL ComfyUI Studio — Base Image Setup Script
# - Reuses container PyTorch/CUDA via --system-site-packages (32GB / RTX 5090 friendly,
#   compatible with any CUDA GPU & no-GPU maintenance mode; never hardcodes GPU arch
#   or compiles CUDA/C++ extensions at setup/boot time).
# - Protects base PyTorch with /root/comfyui-pytorch.constraints.txt.
# - Builds one model-free system image. The client selects storage at runtime.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

VENV_DIR="${VENV_DIR:-/root/venvs/comfyui}"
COMFYUI_DIR="${COMFYUI_DIR:-/root/ComfyUI}"
COMFYUI_REPO="${COMFYUI_REPO:-https://github.com/comfyanonymous/ComfyUI.git}"
COMFYUI_REF="${COMFYUI_REF:-}"
IMAGE_DEFAULTS="$(python3 -c '
import json
import sys

with open(sys.argv[1], encoding="utf-8") as source:
    defaults = json.load(source)
print(defaults["comfyUiRef"], defaults["imageVersion"])
' "${SCRIPT_DIR}/defaults.json")"
read -r DEFAULT_COMFYUI_REF DEFAULT_IMAGE_VERSION <<< "${IMAGE_DEFAULTS}"
AGENT_DEST="${AGENT_DEST:-/root/autodl-agent}"
CONSTRAINTS_FILE="${CONSTRAINTS_FILE:-/root/comfyui-pytorch.constraints.txt}"
PYTHON_CONSTRAINTS_FILE="${PYTHON_CONSTRAINTS_FILE:-${SCRIPT_DIR}/python.constraints.txt}"
IMAGE_VERSION="${IMAGE_VERSION:-${DEFAULT_IMAGE_VERSION}}"

export PIP_DISABLE_PIP_VERSION_CHECK=1

TUNA_SIMPLE_URL="https://pypi.tuna.tsinghua.edu.cn/simple"

strip_index_urls() {
  local src="$1"
  local dst="$2"
  local filter_comfy_web="${3:-0}"
  if [[ "${filter_comfy_web}" == "1" ]]; then
    # Desktop client uses ComfyUI API only: strip ~500MB workflow templates & ~26MB embedded docs
    # (keeps comfyui-frontend-package and all runtime dependencies).
    grep -Ev '^[[:space:]]*(-i|--index-url|--extra-index-url)([[:space:]]|=|$)|^[[:space:]]*comfyui[-_]workflow[-_]templates([[:space:]<>=!~;\[]|$)|^[[:space:]]*comfyui[-_]embedded[-_]docs([[:space:]<>=!~;\[]|$)' "${src}" > "${dst}" || true
  else
    grep -Ev '^[[:space:]]*(-i|--index-url|--extra-index-url)([[:space:]]|=|$)' "${src}" > "${dst}" || true
  fi
}

pip_install_safe() {
  local req_file="$1"
  local filter_comfy_web="${2:-0}"
  local pip_args=(--no-cache-dir -c "${CONSTRAINTS_FILE}" -c "${PYTHON_CONSTRAINTS_FILE}")
  if grep -Eiq '^[[:space:]]*torchaudio[[:space:]]*(#.*)?$' "${req_file}"; then
    PYTHONPATH="${REPO_ROOT}/autodl-agent:${AGENT_DEST}${PYTHONPATH:+:${PYTHONPATH}}" \
      "${VENV_DIR}/bin/python" - "${CONSTRAINTS_FILE}" <<'PY'
import sys
from app.services.network_policy import ensure_torchaudio

result = ensure_torchaudio(sys.executable, sys.argv[1])
if not result.ok:
    sys.exit(result.stderr or result.stdout or "torchaudio installation failed")
PY
    if ! grep -q '^torchaudio==' "${CONSTRAINTS_FILE}"; then
      freeze_pytorch_constraints
    fi
  fi
  local clean_req
  clean_req="$(mktemp /tmp/clean-req-XXXXXX.txt)"
  strip_index_urls "${req_file}" "${clean_req}" "${filter_comfy_web}"

  # Stage 1: AutoDL default index (cleared proxy)
  echo "[setup_base] [pip 1/4] Installing from ${req_file} (no proxy, AutoDL default index)..."
  if env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY \
    "${VENV_DIR}/bin/pip" install "${pip_args[@]}" -r "${clean_req}"; then
    rm -f "${clean_req}"
    return 0
  fi

  # Stage 2: Tsinghua TUNA direct (cleared proxy, avoids throttled network_turbo)
  echo "[setup_base] [pip 2/4] AutoDL default index failed; retrying direct Tsinghua TUNA (no proxy)..."
  if env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY \
    "${VENV_DIR}/bin/pip" install --isolated --index-url "${TUNA_SIMPLE_URL}" "${pip_args[@]}" -r "${clean_req}"; then
    rm -f "${clean_req}"
    return 0
  fi

  # Stage 3: Tsinghua TUNA primary + official PyPI extra-index-url (cleared proxy)
  echo "[setup_base] [pip 3/4] TUNA direct missed bleeding-edge package; retrying TUNA + PyPI extra-index-url (no proxy)..."
  if env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY \
    "${VENV_DIR}/bin/pip" install --isolated --index-url "${TUNA_SIMPLE_URL}" --extra-index-url https://pypi.org/simple "${pip_args[@]}" -r "${clean_req}"; then
    rm -f "${clean_req}"
    return 0
  fi

  # Stage 4: Last resort — isolated /etc/network_turbo subshell + official PyPI
  echo "[setup_base] [pip 4/4] Falling back to official PyPI via isolated /etc/network_turbo subshell..."
  if [[ -f /etc/network_turbo ]]; then
    bash -c 'set -euo pipefail; source /etc/network_turbo; "$@"' bash \
      "${VENV_DIR}/bin/pip" install --isolated --index-url https://pypi.org/simple "${pip_args[@]}" -r "${clean_req}"
  else
    "${VENV_DIR}/bin/pip" install --isolated --index-url https://pypi.org/simple "${pip_args[@]}" -r "${clean_req}"
  fi
  rm -f "${clean_req}"
}

echo "[setup_base] 1/6 Checking system tools (aria2c, curl, git, rsync)..."
MISSING_PKGS=()
command -v aria2c >/dev/null 2>&1 || MISSING_PKGS+=(aria2)
command -v curl >/dev/null 2>&1 || MISSING_PKGS+=(curl)
command -v git >/dev/null 2>&1 || MISSING_PKGS+=(git)
command -v rsync >/dev/null 2>&1 || MISSING_PKGS+=(rsync)
if (( ${#MISSING_PKGS[@]} > 0 )); then
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${MISSING_PKGS[@]}"
  rm -rf /var/lib/apt/lists/*
fi

echo "[setup_base] 2/6 Preparing venv with --system-site-packages at ${VENV_DIR}..."
if [[ ! -d "${VENV_DIR}" ]]; then
  python3 -m venv --system-site-packages "${VENV_DIR}"
fi

echo "[setup_base] 3/6 Freezing container PyTorch constraints..."
freeze_pytorch_constraints() {
  PYTHON_BIN="${VENV_DIR}/bin/python" CONSTRAINTS_FILE="${CONSTRAINTS_FILE}" \
    bash "${SCRIPT_DIR}/freeze_constraints.sh"
}
freeze_pytorch_constraints

echo "[setup_base] 4/6 Installing ComfyUI into ${COMFYUI_DIR}..."
if [[ ! -d "${COMFYUI_DIR}/.git" ]]; then
  if ! git clone --depth 1 --no-checkout "${COMFYUI_REPO}" "${COMFYUI_DIR}"; then
    if [[ -f /etc/network_turbo ]]; then
      echo "[setup_base] Direct git clone failed; retrying with /etc/network_turbo..."
      bash -c 'set -euo pipefail; source /etc/network_turbo; "$@"' bash \
        git clone --depth 1 --no-checkout "${COMFYUI_REPO}" "${COMFYUI_DIR}"
    else
      exit 1
    fi
  fi
fi

if [[ ! -f "${COMFYUI_DIR}/requirements.txt" ]]; then
  COMFYUI_REF="${COMFYUI_REF:-${DEFAULT_COMFYUI_REF}}"
fi
if [[ -n "${COMFYUI_REF}" ]]; then
  if ! git -C "${COMFYUI_DIR}" fetch --depth 1 origin "${COMFYUI_REF}"; then
    [[ -f /etc/network_turbo ]] || exit 1
    bash -c 'set -euo pipefail; source /etc/network_turbo; "$@"' bash \
      git -C "${COMFYUI_DIR}" fetch --depth 1 origin "${COMFYUI_REF}"
  fi
  git -C "${COMFYUI_DIR}" checkout --detach FETCH_HEAD
fi

pip_install_safe "${COMFYUI_DIR}/requirements.txt" 1
pip_install_safe "${SCRIPT_DIR}/requirements-workflows.txt"

echo "[setup_base] 5/6 Installing autodl-agent into ${AGENT_DEST}..."
if [[ -d "${REPO_ROOT}/autodl-agent" && "${REPO_ROOT}/autodl-agent" != "${AGENT_DEST}" ]]; then
  mkdir -p "${AGENT_DEST}"
  cp -a "${REPO_ROOT}/autodl-agent/." "${AGENT_DEST}/"
fi

if [[ ! -f "${AGENT_DEST}/requirements.txt" || ! -f "${AGENT_DEST}/app/main.py" ]]; then
  echo "[setup_base] ERROR: Incomplete autodl-agent at ${AGENT_DEST}. Extract the full installer." >&2
  exit 1
fi
pip_install_safe "${AGENT_DEST}/requirements.txt"

"${VENV_DIR}/bin/python" -c 'import torch, torchaudio; print(f"[setup_base] Verified torch={torch.__version__}, torchaudio={torchaudio.__version__}")'

echo "[setup_base] 6/6 Installing the launcher and universal image metadata..."
mkdir -p \
  "${COMFYUI_DIR}/custom_nodes" \
  "${COMFYUI_DIR}/custom_nodes_disabled"

cp -f "${SCRIPT_DIR}/startup.sh" /root/startup.sh
chmod +x /root/startup.sh

cat > /root/autodl-studio-image.json <<EOF
{
  "image_version": "${IMAGE_VERSION}",
  "vram_profile": "32gb_friendly_default_5090_reference",
  "gpu_arch_restricted": false,
  "image_type": "universal",
  "storage_selection": "runtime",
  "comfyui_dir": "${COMFYUI_DIR}",
  "agent_dir": "${AGENT_DEST}",
  "constraints_file": "${CONSTRAINTS_FILE}"
}
EOF

echo "[setup_base] Base image setup completed (${IMAGE_VERSION}, universal)."
echo "[setup_base] Before saving the image, run: bash ${SCRIPT_DIR}/verify_base.sh"
