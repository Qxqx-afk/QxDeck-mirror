#!/usr/bin/env bash
set -euo pipefail

# AutoDL ComfyUI Studio — Boot Startup Script
# Supports dual storage modes:
#   - data_disk   (standard AutoDL instances):          /root/autodl-tmp
#   - system_disk (AutoDL Pro instances):               /root/qixideck-storage
# Starts ComfyUI (8188) and autodl-agent (8189) in parallel.
# Supports RTX 5090 (32GB friendly), other CUDA GPUs, and AutoDL no-GPU maintenance mode.

VENV_DIR="${VENV_DIR:-/root/venvs/comfyui}"
COMFYUI_DIR="${COMFYUI_DIR:-/root/ComfyUI}"
AGENT_DIR="${AGENT_DIR:-/root/autodl-agent}"
STORAGE_MARKER_FILE="${STORAGE_MARKER_FILE:-/root/.qixideck-storage}"

DATA_DISK_ROOT="/root/autodl-tmp"
SYSTEM_DISK_ROOT="/root/qixideck-storage"

# Resolve STORAGE_TARGET & DATA_DISK with priority:
# 1) Explicit STORAGE_TARGET env var
# 2) Explicit DATA_DISK env var
# 3) Persisted /root/.qixideck-storage marker
# No selection on a fresh image: leave storage untouched until the client connects.
RAW_TARGET="${STORAGE_TARGET:-}"
RAW_DATA_DISK="${DATA_DISK:-}"

if [[ -z "${RAW_TARGET}" && -z "${RAW_DATA_DISK}" && -f "${STORAGE_MARKER_FILE}" ]]; then
  RAW_TARGET="$(tr -d '[:space:]' < "${STORAGE_MARKER_FILE}" 2>/dev/null || true)"
fi

if [[ "${RAW_TARGET}" == "system_disk" ]]; then
  STORAGE_TARGET="system_disk"
  DATA_DISK="${RAW_DATA_DISK:-${SYSTEM_DISK_ROOT}}"
elif [[ "${RAW_TARGET}" == "data_disk" ]]; then
  STORAGE_TARGET="data_disk"
  DATA_DISK="${RAW_DATA_DISK:-${DATA_DISK_ROOT}}"
elif [[ -n "${RAW_TARGET}" ]]; then
  echo "[startup] Invalid storage target. Choose data_disk or system_disk." >&2
  exit 1
elif [[ -n "${RAW_DATA_DISK}" ]]; then
  DATA_DISK="${RAW_DATA_DISK}"
  if [[ "${DATA_DISK}" == "${DATA_DISK_ROOT}" || "${DATA_DISK}" == "${DATA_DISK_ROOT}/"* ]]; then
    STORAGE_TARGET="data_disk"
  else
    STORAGE_TARGET="system_disk"
  fi
else
  echo "[startup] No storage selected. Connect with QiXiDeck or set STORAGE_TARGET=data_disk or system_disk."
  exit 0
fi

COMFYUI_HOST="${COMFYUI_HOST:-127.0.0.1}"
COMFYUI_PORT="${COMFYUI_PORT:-8188}"
AGENT_HOST="${AGENT_HOST:-127.0.0.1}"
AGENT_PORT="${AGENT_PORT:-8189}"

MODELS_DIR="${DATA_DISK}/ComfyUI-models"
RUNTIME_DIR="${DATA_DISK}/ComfyUI-runtime"
LOG_DIR="${DATA_DISK}/logs"
# Keep PID files in a single storage-independent directory so switching disks cleanly tracks PIDs.
RUN_DIR="${QIXIDECK_RUN_DIR:-/tmp/qixideck-run}"

mkdir -p \
  "${MODELS_DIR}" \
  "${RUNTIME_DIR}/input" \
  "${RUNTIME_DIR}/output" \
  "${RUNTIME_DIR}/temp" \
  "${RUNTIME_DIR}/run" \
  "${RUN_DIR}" \
  "${LOG_DIR}"

# Remember the selection for subsequent starts on this instance.
printf '%s\n' "${STORAGE_TARGET}" > "${STORAGE_MARKER_FILE}" 2>/dev/null || true

PYTHON_BIN="${VENV_DIR}/bin/python"
if [[ ! -x "${PYTHON_BIN}" ]]; then
  PYTHON_BIN="$(command -v python3)"
fi

stop_pid_file() {
  local pid_file="$1"
  if [[ -f "${pid_file}" ]]; then
    local pid
    pid="$(cat "${pid_file}" 2>/dev/null || true)"
    if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
      kill -TERM "${pid}" 2>/dev/null || true
      for _ in $(seq 1 16); do
        kill -0 "${pid}" 2>/dev/null || break
        sleep 0.25
      done
      kill -KILL "${pid}" 2>/dev/null || true
    fi
    rm -f "${pid_file}"
  fi
}

is_pid_running() {
  local pid_file="$1"
  local expected_pattern="${2:-}"
  if [[ -f "${pid_file}" ]]; then
    local pid
    pid="$(cat "${pid_file}" 2>/dev/null || true)"
    if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
      if [[ -z "${expected_pattern}" ]]; then
        return 0
      fi
      if [[ -r "/proc/${pid}/cmdline" ]] && tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null | grep -Fq "${expected_pattern}"; then
        return 0
      fi
    fi
    rm -f "${pid_file}"
  fi
  return 1
}

COMFY_PID_FILE="${RUN_DIR}/comfyui.pid"
AGENT_PID_FILE="${RUN_DIR}/autodl-agent.pid"

if [[ "${FORCE_RESTART:-0}" == "1" ]]; then
  echo "[startup] FORCE_RESTART=1 requested; stopping existing ComfyUI and autodl-agent..."
  stop_pid_file "${COMFY_PID_FILE}"
  stop_pid_file "${AGENT_PID_FILE}"
  stop_pid_file "${DATA_DISK_ROOT}/ComfyUI-runtime/run/comfyui.pid"
  stop_pid_file "${DATA_DISK_ROOT}/ComfyUI-runtime/run/autodl-agent.pid"
  stop_pid_file "${SYSTEM_DISK_ROOT}/ComfyUI-runtime/run/comfyui.pid"
  stop_pid_file "${SYSTEM_DISK_ROOT}/ComfyUI-runtime/run/autodl-agent.pid"
  pkill -f "[u]vicorn app.main:app" 2>/dev/null || true
  pkill -f "[m]ain.py.*--port ${COMFYUI_PORT}" 2>/dev/null || true
  sleep 0.8
fi

HAS_GPU=0
if command -v nvidia-smi >/dev/null 2>&1; then
  GPU_NAME_CHECK="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -n 1 || true)"
  if [[ -n "${GPU_NAME_CHECK}" ]]; then
    HAS_GPU=1
  fi
fi

echo "[startup] Active storage target: ${STORAGE_TARGET} (root=${DATA_DISK}, models=${MODELS_DIR})"

if is_pid_running "${COMFY_PID_FILE}" "--models-directory ${MODELS_DIR}"; then
  echo "[startup] ComfyUI is already running with matching models_dir (PID $(cat "${COMFY_PID_FILE}"))."
else
  # If ComfyUI was running with a different models_dir, stop it first.
  stop_pid_file "${COMFY_PID_FILE}"
  stop_pid_file "${DATA_DISK_ROOT}/ComfyUI-runtime/run/comfyui.pid"
  stop_pid_file "${SYSTEM_DISK_ROOT}/ComfyUI-runtime/run/comfyui.pid"

  # Default 32GB-friendly args: no --lowvram throttling, no GPU-arch lock.
  COMFY_ARGS=(
    main.py
    --listen "${COMFYUI_HOST}"
    --port "${COMFYUI_PORT}"
    --models-directory "${MODELS_DIR}"
    --input-directory "${RUNTIME_DIR}/input"
    --output-directory "${RUNTIME_DIR}/output"
    --temp-directory "${RUNTIME_DIR}/temp"
    --preview-method auto
    --max-upload-size 1024
  )

  if [[ "${HAS_GPU}" -eq 0 ]]; then
    echo "[startup] No GPU detected (AutoDL maintenance mode). Launching ComfyUI with --cpu."
    COMFY_ARGS+=(--cpu)
  else
    echo "[startup] GPU detected. Launching ComfyUI on ${COMFYUI_HOST}:${COMFYUI_PORT} (32GB-friendly defaults)."
  fi

  if [[ -n "${COMFYUI_EXTRA_ARGS:-}" ]]; then
    # shellcheck disable=SC2206
    EXTRA_ARR=(${COMFYUI_EXTRA_ARGS})
    COMFY_ARGS+=("${EXTRA_ARR[@]}")
  fi

  (
    cd "${COMFYUI_DIR}"
    nohup "${PYTHON_BIN}" "${COMFY_ARGS[@]}" </dev/null >> "${LOG_DIR}/comfyui.log" 2>&1 &
    echo $! > "${COMFY_PID_FILE}"
  )
  echo "[startup] ComfyUI started (PID $(cat "${COMFY_PID_FILE}"))."
fi

if is_pid_running "${AGENT_PID_FILE}" "uvicorn"; then
  echo "[startup] autodl-agent is already running (PID $(cat "${AGENT_PID_FILE}"))."
else
  stop_pid_file "${DATA_DISK_ROOT}/ComfyUI-runtime/run/autodl-agent.pid"
  stop_pid_file "${SYSTEM_DISK_ROOT}/ComfyUI-runtime/run/autodl-agent.pid"
  echo "[startup] Launching autodl-agent on ${AGENT_HOST}:${AGENT_PORT}..."
  (
    cd "${AGENT_DIR}"
    export AUTODL_STORAGE_TARGET="${STORAGE_TARGET}"
    export AUTODL_DATA_DISK="${DATA_DISK}"
    export AUTODL_MODELS_DIR="${MODELS_DIR}"
    export AUTODL_INPUT_DIR="${RUNTIME_DIR}/input"
    export QIXIDECK_RUN_DIR="${RUN_DIR}"
    export COMFYUI_BASE_URL="http://${COMFYUI_HOST}:${COMFYUI_PORT}"
    nohup "${PYTHON_BIN}" -m uvicorn app.main:app \
      --host "${AGENT_HOST}" \
      --port "${AGENT_PORT}" \
      </dev/null >> "${LOG_DIR}/autodl-agent.log" 2>&1 &
    echo $! > "${AGENT_PID_FILE}"
  )
  echo "[startup] autodl-agent started (PID $(cat "${AGENT_PID_FILE}"))."
fi

# Verify local agent health explicitly bypassing any proxy variables.
for _ in $(seq 1 15); do
  if curl --noproxy '*' -fsS "http://${AGENT_HOST}:${AGENT_PORT}/health" >/dev/null 2>&1; then
    echo "[startup] autodl-agent /health is ready."
    break
  fi
  sleep 1
done

echo "[startup] Services launched. Logs: ${LOG_DIR}/comfyui.log, ${LOG_DIR}/autodl-agent.log"
