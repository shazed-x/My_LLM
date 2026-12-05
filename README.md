# My LLM

Native GPU model server for My_agent. Runs Ollama or vLLM plus LiteLLM on Ubuntu and exposes the authenticated model API privately through Tailscale. The setup uses no Docker.

## First setup

```bash
git clone https://github.com/shazed-x/My_LLM.git
cd My_LLM
chmod +x setup.sh
./setup.sh
```

The wizard asks which backend to run, the model URL/repository, GPU/context settings, and whether to enable Tailscale. No API-key prompt is required. On a normal Ubuntu host it uses systemd. On container hosts without systemd it starts services as logged background processes; those processes end when the host/container stops, so rerun setup after a restart.

When the GPU server is not authenticated to Tailscale, setup prints a login link. Open it and sign in. The first time Serve is used, Tailscale may print a second tailnet administration link to enable Serve. Approve it, then rerun setup if needed. Install Tailscale on each laptop and sign in to the same tailnet. The setup prints the private gateway URL to give My_agent.

NVIDIA driver must already be installed and available through `nvidia-smi`. The installer installs common Ubuntu build/download packages, Python, LiteLLM, Hugging Face Hub CLI, and the selected inference engine. vLLM and LiteLLM use separate Python environments.

## Model input

- **Ollama library model:** `qwen2.5-coder:14b` or an Ollama library URL.
- **Hugging Face GGUF in Ollama:** use Ollama's `hf.co/OWNER/REPO:QUANT` form, such as `hf.co/bartowski/Some-Model-GGUF:Q4_K_M`.
- **vLLM:** Hugging Face repo ID (`OWNER/REPO`) or repository URL. A gated repo may require the Hugging Face token entered in setup.

Check model size and license before download. Ensure the model and context fit the server's memory.

## Connection and API

The gateway listens on localhost port 4000 by default; Tailscale Serve exposes it only to the tailnet over HTTPS. The laptop agent uses `https://SERVER-MAGICDNS-NAME.ts.net/v1`. LiteLLM bearer-key authentication is disabled to avoid a second credential; Tailscale membership is the access boundary. Any device/user admitted to your tailnet can call this model, so keep tailnet membership and ACLs restricted to devices you trust. API routes include OpenAI-compatible `/v1/models` and `/v1/chat/completions` plus LiteLLM's Anthropic-compatible `/v1/messages`.

When `LLM_BACKEND=ollama`, setup exposes a restricted loopback proxy at the private Tailscale path `/ollama`. It only permits Ollama model listing (`GET /api/tags`) and pulling (`POST /api/pull`); Ollama itself stays bound to localhost, and its other administrative routes are not exposed. The laptop agent can list installed models, request a pull with progress, and select an installed model. Downloads run on the GPU server. Models published as Ollama library tags work directly; Hugging Face GGUF repos supported by Ollama can use tags such as `hf.co/OWNER/REPO:Q4_K_M`. This path is reachable by members of your tailnet, so keep membership restricted to trusted devices. Use `my-agent models`, `my-agent pull MODEL`, and `my-agent use MODEL` on the laptop.

Tailscale Serve must be enabled for the tailnet on first use. Never enable Tailscale Funnel or open the gateway publicly for this setup. The no-key mode is accepted by LiteLLM only with its dangerous-configuration opt-in; it is appropriate here only because the gateway is loopback-bound and Tailscale Serve is private.

## Operations

```bash
./scripts/healthcheck.sh
./scripts/pull_models.sh MODEL_TAG [MODEL_TAG ...]
```

Service logs:

```bash
sudo journalctl -u gpu-llm-gateway -f
sudo journalctl -u gpu-llm-backend -f   # vLLM
sudo journalctl -u ollama -f            # Ollama
```

On container hosts without systemd, setup writes logs under `/var/log/` and process IDs under `/var/run/`.
