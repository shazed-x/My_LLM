#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$SCRIPT_DIR"
SUDO=()
(( EUID == 0 )) || SUDO=(sudo)
log() { printf '[%s] %s\n' "$(date -Is)" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
SYSTEMD=false
[[ "$(ps -p 1 -o comm= 2>/dev/null | tr -d ' ')" != systemd ]] || SYSTEMD=true
start_background() {
  local name=$1; shift
  local pidfile="/var/run/${name}.pid" logfile="/var/log/${name}.log" pid=''
  if [[ -f "$pidfile" ]]; then pid=$(<"$pidfile"); fi
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then log "$name is already running (PID $pid)."; return; fi
  nohup "$@" </dev/null >>"$logfile" 2>&1 &
  printf '%s\n' "$!" >"$pidfile"
  log "Started $name (PID $(<"$pidfile")); logs: $logfile"
}
usage() { printf 'Usage: %s [--non-interactive]\n' "$0"; }
INTERACTIVE=true
while (($#)); do
  case "$1" in
    --non-interactive) INTERACTIVE=false ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

[[ -f /etc/os-release ]] || die 'Ubuntu 22.04/24.04 is required.'
. /etc/os-release
[[ "$ID" == ubuntu && ( "$VERSION_ID" == 22.04 || "$VERSION_ID" == 24.04 ) ]] || die 'Ubuntu 22.04/24.04 is required.'
command -v python3 >/dev/null || die 'python3 is required.'
[[ -f .env ]] || install -m 600 .env.example .env
chmod 600 .env

# Write one dotenv key safely while retaining comments and unrelated settings.
set_env() {
  local name=$1 value=$2
  NAME="$name" VALUE="$value" python3 - <<'PY'
import os
from pathlib import Path
p = Path('.env')
name, value = os.environ['NAME'], os.environ['VALUE']
lines = p.read_text().splitlines()
replacement = f'{name}={value}'
for i, line in enumerate(lines):
    if line.startswith(name + '='):
        lines[i] = replacement
        break
else:
    lines.append(replacement)
p.write_text('\n'.join(lines) + '\n')
p.chmod(0o600)
PY
}
get_env() { sed -n "s/^$1=//p" .env | tail -n 1; }
ask() {
  local label=$1 current=$2 answer
  if [[ "$INTERACTIVE" != true ]]; then printf -v "$3" '%s' "$current"; return; fi
  read -r -p "$label [$current]: " answer </dev/tty
  printf -v "$3" '%s' "${answer:-$current}"
}
ask_choice() {
  local label=$1 current=$2 valid=$3 value
  while true; do
    ask "$label" "$current" value
    case " $valid " in *" $value "*) printf -v "$4" '%s' "$value"; return;; esac
    printf 'Choose one of: %s\n' "$valid" >&2
  done
}

# Configure interactively; reruns default to the saved values.
if [[ "$INTERACTIVE" == true ]]; then
  printf '\nGPU LLM server setup — press Enter to keep each shown default.\n\n'
  ask_choice 'Inference backend (vllm/ollama)' "$(get_env LLM_BACKEND)" 'vllm ollama' BACKEND
  set_env LLM_BACKEND "$BACKEND"
  ask 'Gateway port' "$(get_env GATEWAY_PORT)" VALUE; [[ "$VALUE" =~ ^[0-9]+$ ]] && (( VALUE > 0 && VALUE < 65536 )) || die 'Gateway port must be 1-65535.'; set_env GATEWAY_PORT "$VALUE"
  if [[ "$BACKEND" == vllm ]]; then
    ask 'Model URL or Hugging Face repo ID' "https://huggingface.co/$(get_env VLLM_MODEL)" VALUE
    VALUE=${VALUE#https://huggingface.co/}; VALUE=${VALUE%/}
    [[ "$VALUE" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._/-]+$ ]] || die 'Enter a Hugging Face URL or owner/model repo ID.'
    set_env VLLM_MODEL "$VALUE"
    ask 'Maximum context length' "$(get_env MAX_MODEL_LEN)" VALUE; [[ "$VALUE" =~ ^[0-9]+$ ]] || die 'Context length must be numeric.'; set_env MAX_MODEL_LEN "$VALUE"
    ask 'GPU memory utilization (0.1-1.0)' "$(get_env GPU_MEMORY_UTILIZATION)" VALUE; set_env GPU_MEMORY_UTILIZATION "$VALUE"
    ask 'Tensor parallel size' "$(get_env TENSOR_PARALLEL_SIZE)" VALUE; [[ "$VALUE" =~ ^[1-9][0-9]*$ ]] || die 'Tensor parallel size must be positive.'; set_env TENSOR_PARALLEL_SIZE "$VALUE"
    read -r -s -p 'Hugging Face token (Enter keeps saved value): ' TOKEN </dev/tty; printf '\n'
    [[ -n "$TOKEN" ]] && set_env HF_TOKEN "$TOKEN"
  else
    ask 'Ollama model URL or library tag' "$(get_env OLLAMA_DEFAULT_MODEL)" VALUE
    VALUE=${VALUE#https://ollama.com/library/}; VALUE=${VALUE%/}
    set_env OLLAMA_DEFAULT_MODEL "$VALUE"
    ask 'Ollama context length' "$(get_env OLLAMA_NUM_CTX)" VALUE; [[ "$VALUE" =~ ^[0-9]+$ ]] || die 'Context length must be numeric.'; set_env OLLAMA_NUM_CTX "$VALUE"
  fi
  ask_choice 'Enable private Tailscale access? (yes/no)' yes 'yes no' TS_ANSWER
  [[ "$TS_ANSWER" == yes ]] && set_env TAILSCALE_ENABLE true || set_env TAILSCALE_ENABLE false
  if [[ "$TS_ANSWER" == yes ]]; then
    ask 'Tailscale device name' "$(get_env TAILSCALE_HOSTNAME)" VALUE; set_env TAILSCALE_HOSTNAME "$VALUE"
    read -r -s -p 'Optional Tailscale auth key (Enter for browser login): ' TOKEN </dev/tty; printf '\n'
    [[ -n "$TOKEN" ]] && set_env TAILSCALE_AUTHKEY "$TOKEN"
  fi
  ask_choice 'Open gateway directly on public network? (not recommended)' "$(get_env EXPOSE_PUBLIC_PORT)" 'true false' VALUE
  set_env EXPOSE_PUBLIC_PORT "$VALUE"
  CURRENT_KEY=$(get_env API_KEY)
  if [[ -z "$CURRENT_KEY" || "$CURRENT_KEY" == changeme ]]; then CURRENT_KEY="sk-gpu-$(openssl rand -hex 32)"; fi
  set_env API_KEY "$CURRENT_KEY"
  log 'Saved settings in .env with owner-only permissions.'
fi

# Load validated settings after the wizard; .env is trusted operator configuration.
set -a
# shellcheck disable=SC1091
. ./.env
set +a
: "${API_KEY:?API_KEY is required in .env}"
[[ "$LLM_BACKEND" == vllm || "$LLM_BACKEND" == ollama ]] || die 'LLM_BACKEND must be vllm or ollama.'
[[ "$EXPOSE_PUBLIC_PORT" == true || "$EXPOSE_PUBLIC_PORT" == false ]] || die 'EXPOSE_PUBLIC_PORT must be true or false.'

# LiteLLM must target the selected backend on the Compose network.
if [[ "$LLM_BACKEND" == ollama ]]; then
  set_env LLM_MODEL "ollama/${OLLAMA_DEFAULT_MODEL}"
  set_env LLM_API_BASE 'http://127.0.0.1:11434'
  export LLM_MODEL="ollama/${OLLAMA_DEFAULT_MODEL}" LLM_API_BASE='http://127.0.0.1:11434'
else
  set_env LLM_MODEL "openai/${VLLM_MODEL}"
  set_env LLM_API_BASE "http://127.0.0.1:${VLLM_PORT:-8000}/v1"
  export LLM_MODEL="openai/${VLLM_MODEL}" LLM_API_BASE="http://127.0.0.1:${VLLM_PORT:-8000}/v1"
fi
set_env LLM_BACKEND_KEY sk-local-backend
if [[ "$API_KEY" == changeme ]]; then
  API_KEY="sk-gpu-$(openssl rand -hex 32)"
  set_env API_KEY "$API_KEY"
  export API_KEY
fi

log 'GPU detected:'
"${SUDO[@]}" apt-get update -qq
"${SUDO[@]}" apt-get install -y ca-certificates curl wget git jq unzip zstd build-essential pkg-config python3-dev python3-venv python3-pip
if ! command -v nvidia-smi >/dev/null || ! nvidia-smi >/dev/null 2>&1; then
  die 'NVIDIA driver is missing or unavailable. Install/configure the GPU driver separately, reboot if needed, then rerun setup.'
fi
nvidia-smi --query-gpu=name,memory.total --format=csv,noheader
log 'Installing native Python environment; Docker is not used.'
NATIVE_ROOT=/opt/gpu-llm-server
"${SUDO[@]}" mkdir -p "$NATIVE_ROOT"
"${SUDO[@]}" python3 -m venv "$NATIVE_ROOT/gateway-venv"
"${SUDO[@]}" "$NATIVE_ROOT/gateway-venv/bin/pip" install --upgrade pip
"${SUDO[@]}" "$NATIVE_ROOT/gateway-venv/bin/pip" install 'litellm[proxy]'
"${SUDO[@]}" "$NATIVE_ROOT/gateway-venv/bin/pip" install huggingface_hub
"${SUDO[@]}" "$NATIVE_ROOT/gateway-venv/bin/hf" --version
if [[ "$LLM_BACKEND" == vllm ]]; then
  "${SUDO[@]}" python3 -m venv "$NATIVE_ROOT/vllm-venv"
  "${SUDO[@]}" "$NATIVE_ROOT/vllm-venv/bin/pip" install --upgrade pip
  "${SUDO[@]}" "$NATIVE_ROOT/vllm-venv/bin/pip" install vllm
else
  if ! command -v ollama >/dev/null; then curl -fsSL https://ollama.com/install.sh | "${SUDO[@]}" sh; fi
fi

TAILSCALE_ENABLED=false
if [[ "${TAILSCALE_ENABLE:-true}" == true ]]; then
  command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | "${SUDO[@]}" sh
  TS_SOCKET=/var/run/tailscale/tailscaled.sock
  if [[ "$SYSTEMD" == true ]]; then
    "${SUDO[@]}" systemctl enable --now tailscaled || die 'Could not start tailscaled; inspect journalctl -u tailscaled.'
  else
    "${SUDO[@]}" mkdir -p /var/lib/tailscale /var/run/tailscale
    if ! pgrep -f 'tailscaled.*tailscaled.sock' >/dev/null; then
      "${SUDO[@]}" nohup tailscaled --state=/var/lib/tailscale/tailscaled.state --socket="$TS_SOCKET" --tun=userspace-networking --socks5-server=127.0.0.1:1055 </dev/null >>/var/log/tailscaled.log 2>&1 &
      sleep 2
    fi
  fi
  tailscale_cmd() { "${SUDO[@]}" tailscale --socket="$TS_SOCKET" "$@"; }
  for _ in {1..20}; do
    tailscale_cmd status >/dev/null 2>&1 && break
    sleep 1
  done
  if [[ -n "${TAILSCALE_AUTHKEY:-}" ]]; then
    tailscale_cmd up --authkey="$TAILSCALE_AUTHKEY" --hostname="${TAILSCALE_HOSTNAME:-gpu-llm-server}" --accept-routes
  else
    TS_STATE=$(tailscale_cmd status --json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin).get("BackendState", "Stopped"))' 2>/dev/null || true)
    if [[ "$TS_STATE" != Running ]]; then
      log 'Open the Tailscale login URL printed next to add this GPU server to your tailnet.'
      tailscale_cmd up --hostname="${TAILSCALE_HOSTNAME:-gpu-llm-server}" --accept-routes || true
      read -r -p 'After approving the GPU server in your browser, press Enter: ' </dev/tty
      tailscale_cmd up --hostname="${TAILSCALE_HOSTNAME:-gpu-llm-server}" --accept-routes
    fi
  fi
  TAILSCALE_ENABLED=true
fi
if command -v ufw >/dev/null && "${SUDO[@]}" ufw status | grep -q 'Status: active'; then
  [[ "$EXPOSE_PUBLIC_PORT" != true ]] || "${SUDO[@]}" ufw allow "${GATEWAY_PORT:-4000}/tcp"
fi

if [[ "$LLM_BACKEND" == ollama ]]; then
  if [[ "$SYSTEMD" == true ]]; then
    "${SUDO[@]}" systemctl enable --now ollama
  else
    start_background ollama-server ollama serve
  fi
  until ollama list >/dev/null 2>&1; do sleep 2; done
  ollama pull "$OLLAMA_DEFAULT_MODEL"
fi
"${SUDO[@]}" install -m 600 .env "$NATIVE_ROOT/server.env"
if [[ "$LLM_BACKEND" == vllm && "$SYSTEMD" == true ]]; then
  "${SUDO[@]}" tee "$NATIVE_ROOT/run-backend.sh" >/dev/null <<'RUNNER'
#!/usr/bin/env bash
set -Eeuo pipefail
set -a; . /opt/gpu-llm-server/server.env; set +a
exec /opt/gpu-llm-server/vllm-venv/bin/vllm serve "$VLLM_MODEL" --host 127.0.0.1 --port "${VLLM_PORT:-8000}" --max-model-len "$MAX_MODEL_LEN" --gpu-memory-utilization "$GPU_MEMORY_UTILIZATION" --tensor-parallel-size "$TENSOR_PARALLEL_SIZE" --enable-auto-tool-choice --tool-call-parser hermes
RUNNER
  "${SUDO[@]}" chmod 755 "$NATIVE_ROOT/run-backend.sh"
  BACKEND_EXEC="$NATIVE_ROOT/run-backend.sh"
else
  BACKEND_EXEC=/usr/bin/ollama
fi
if [[ "$LLM_BACKEND" == vllm ]]; then
  "${SUDO[@]}" tee /etc/systemd/system/gpu-llm-backend.service >/dev/null <<UNIT
[Unit]
Description=Native vLLM model server
After=network-online.target
[Service]
Type=simple
User=root
ExecStart=$BACKEND_EXEC
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
UNIT
  "${SUDO[@]}" systemctl daemon-reload
  "${SUDO[@]}" systemctl enable --now gpu-llm-backend
elif [[ "$LLM_BACKEND" == vllm ]]; then
  start_background gpu-llm-backend "$BACKEND_EXEC"
fi
if [[ "$SYSTEMD" == true ]]; then
"${SUDO[@]}" tee /etc/systemd/system/gpu-llm-gateway.service >/dev/null <<UNIT
[Unit]
Description=LiteLLM API gateway
After=network-online.target
[Service]
Type=simple
User=root
WorkingDirectory=$SCRIPT_DIR
EnvironmentFile=$NATIVE_ROOT/server.env
ExecStart=$NATIVE_ROOT/gateway-venv/bin/litellm --config $SCRIPT_DIR/litellm_config.yaml --host 127.0.0.1 --port ${GATEWAY_PORT:-4000}
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
UNIT
"${SUDO[@]}" systemctl daemon-reload
"${SUDO[@]}" systemctl enable --now gpu-llm-gateway
else
  start_background gpu-llm-gateway "$NATIVE_ROOT/gateway-venv/bin/litellm" --config "$SCRIPT_DIR/litellm_config.yaml" --host 127.0.0.1 --port "${GATEWAY_PORT:-4000}"
fi
TAILSCALE_URL=''
if [[ "$TAILSCALE_ENABLED" == true ]]; then
  tailscale_cmd serve --bg "${GATEWAY_PORT:-4000}"
  TAILSCALE_DNS=$(tailscale_cmd status --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["Self"].get("DNSName", "").rstrip("."))')
  [[ -n "$TAILSCALE_DNS" ]] && TAILSCALE_URL="https://${TAILSCALE_DNS}/v1"
fi
printf '\nSetup complete. Backend: %s\nGateway: http://127.0.0.1:%s/v1\n' "$LLM_BACKEND" "${GATEWAY_PORT:-4000}"
if [[ -n "$TAILSCALE_URL" ]]; then
  printf 'Laptop URL: %s\n\nInstall Tailscale on your laptop and sign in to the same account.\nThe My_agent laptop setup will find this server automatically.\n' "$TAILSCALE_URL"
fi
printf '\nCopy this API key into the My_agent laptop setup when prompted (input is hidden):\n%s\nKeep this key private.\n' "$API_KEY"
printf 'Run ./scripts/healthcheck.sh to verify the gateway.\n'
