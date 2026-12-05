#!/usr/bin/env bash
set -euo pipefail

# Pull multiple models into the running Ollama container
if ! docker ps --format '{{.Names}}' | grep -q '^gpu-ollama$'; then
  echo "[ERROR] gpu-ollama container is not running. Set LLM_BACKEND=ollama in .env and run ./setup.sh"
  exit 1
fi

MODELS=("$@")
if [[ ${#MODELS[@]} -eq 0 ]]; then
  MODELS=("qwen2.5-coder:32b" "deepseek-r1:14b" "llama3.1:8b")
fi

for m in "${MODELS[@]}"; do
  echo "[INFO] Pulling $m..."
  docker exec gpu-ollama ollama pull "$m"
done
echo "[OK] All models pulled."
