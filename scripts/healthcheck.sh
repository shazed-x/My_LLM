#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$ROOT"
[[ -f .env ]] || { echo '.env missing; copy .env.example and configure it' >&2; exit 1; }
set -a; . ./.env; set +a
command -v nvidia-smi >/dev/null && nvidia-smi >/dev/null || { echo 'GPU visibility failed' >&2; exit 1; }
BACKEND="${LLM_BACKEND:-vllm}"
if [[ "$BACKEND" == ollama ]]; then MODEL="${OLLAMA_DEFAULT_MODEL:?}"; else MODEL="${VLLM_MODEL:?}"; fi
URL="http://127.0.0.1:${GATEWAY_PORT:-4000}"
if [[ "$BACKEND" == ollama ]]; then
  curl --fail --silent --show-error "http://127.0.0.1:${OLLAMA_PROXY_PORT:-11435}/api/tags" >/dev/null
fi
curl --fail --silent --show-error "$URL/v1/models" >/dev/null
curl --fail --silent --show-error -H 'Content-Type: application/json' "$URL/v1/chat/completions" -d "{\"model\":\"default\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with OK\"}],\"max_tokens\":8}" >/dev/null
echo 'GPU, backend models, gateway models, and chat round-trip: OK'
