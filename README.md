# open-webui-mac

Run [Open WebUI](https://openwebui.com) inside an isolated, rootless [Podman](https://podman.io) container on macOS while [Ollama](https://ollama.com) runs natively on your Mac with Apple Silicon Metal GPU acceleration — zero cloud API dependencies.

- **Local-only by default:** Bound strictly to `127.0.0.1:3000` (never exposed on Wi-Fi/LAN unless you explicitly opt in) with frictionless single-user mode (`WEBUI_AUTH=false`) and telemetry disabled.
- **Native GPU speed:** Ollama runs directly on macOS so local LLMs use Metal and unified memory at full speed, reached from the container via `host.containers.internal`.
- **Hardened & easy to maintain:** Runs rootless with `--cap-drop=ALL` and `--security-opt=no-new-privileges`, persists chats and RAG documents in a named Podman volume, and upgrades in one command (`make update`).

---

## Table of Contents

- [Architecture](#architecture)
- [Prerequisites & Installation](#prerequisites--installation)
- [Quick Start](#quick-start)
- [Choosing a Model & Host Ollama Tuning](#choosing-a-model--host-ollama-tuning)
- [Security, Privacy & Persistence](#security-privacy--persistence)
- [Reference: Make Targets & Variables](#reference-make-targets--variables)
- [Troubleshooting](#troubleshooting)
- [Repository Structure](#repository-structure)
- [License](#license)

---

## Architecture

```mermaid
flowchart LR
    subgraph Mac["macOS host"]
        Browser["Browser (http://127.0.0.1:3000)"]
        Ollama["Ollama.app (Metal GPU), localhost:11434"]
        subgraph VM["Podman machine (Linux VM)"]
            WebUI["open-webui container (port 8080, --cap-drop=ALL)"]
            VolData[("open-webui data volume (/app/backend/data)")]
        end
    end
    Browser -- "127.0.0.1:3000 -> 8080" --> WebUI
    WebUI -- "http://host.containers.internal:11434" --> Ollama
    WebUI -- "chats, settings & RAG docs" --> VolData
```

- **Ollama** runs natively on macOS (`localhost:11434`) for full Metal/MLX GPU throughput.
- **Open WebUI** runs inside your rootless Podman Linux VM and connects to host Ollama via `http://host.containers.internal:11434`.
- **Chats, prompts, settings, and uploaded RAG documents** persist across container restarts and image upgrades inside the `open-webui` Podman volume.

---

## Prerequisites & Installation

**Supported hardware:** Apple Silicon Macs (M1/M2/M3/M4/M5+) are strongly recommended for Metal GPU acceleration; Intel Macs (`amd64`) are also supported.

### 1. Xcode Command Line Tools (`make`, `curl`, `python3`)

```bash
xcode-select --install
```

### 2. Podman & Linux VM (4 GB+ RAM)

Install the Podman CLI (and optionally Podman Desktop) via Homebrew, or download from [podman.io](https://podman.io) / [podman-desktop.io](https://podman-desktop.io):

```bash
brew install podman
brew install --cask podman-desktop   # optional GUI + start-at-login support
```

Create and start the Podman Linux VM with **at least 4 GB of RAM** (use `8192` if you also run heavy developer containers on the same Podman machine):

```bash
podman machine init --memory 4096
podman machine start
podman machine list
```

> [!TIP]
> If you already created a Podman machine with the default 2 GB RAM allocation, resize it so Open WebUI's built-in RAG embedding/Whisper models have enough headroom:
> ```bash
> podman machine stop && podman machine set --memory 4096 && podman machine start
> ```

### 3. Ollama for macOS (`Ollama.app`)

Install the official **Ollama.app** bundle (which provides both the menu bar app and the `ollama` CLI), or download it from [ollama.com/download](https://ollama.com/download) and move it to `/Applications`:

```bash
brew install --cask ollama-app
open -a Ollama
```

> [!WARNING]
> **Install the `ollama-app` cask (or `Ollama.app`), not the CLI-only `brew install ollama` formula.**
> [`scripts/ollama-host.sh`](./scripts/ollama-host.sh) manages `Ollama.app` via `launchctl` and integrates with its **Settings → Context length** slider. If you previously installed the CLI formula, see [Switching from Homebrew CLI `ollama`](#warning-about-homebrew-cli-only-ollama-formula).

---

## Quick Start

1. In the **Ollama** macOS menu bar icon → **Settings**, raise **Context length** from the `4k` default to `32k`–`128k` (see [memory sizing below](#choosing-a-model--host-ollama-tuning)).
2. From the root of this repository, run:

```bash
# 1. Enable Flash Attention, KV cache & 30m keep-alive on macOS and restart Ollama.app
make ollama-config

# 2. Download the default model (qwen3.8:27b), or pass MODEL=<tag>
make pull

# 3. Start Open WebUI in the background (waits until http://127.0.0.1:3000/health is ready)
make start

# 4. Open http://127.0.0.1:3000 in your default macOS browser
make open
```

### Day-to-Day Commands & Variations

```bash
# Check container health, active port, volume, and loaded Ollama models
make status

# Upgrade Open WebUI to the newest release while keeping all saved chats & settings
make update

# Stop Open WebUI when not in use (data stays safe in the 'open-webui' volume)
make stop

# Use a different local port or the lightweight ':slim' image (~1.5 GB vs ~4 GB)
make restart PORT=8080
make restart IMAGE=ghcr.io/open-webui/open-webui:slim

# Enable Open WebUI's multi-user login screen (or expose safely on your home LAN)
make restart WEBUI_AUTH=true
make restart BIND_ADDR=0.0.0.0 WEBUI_AUTH=true
```

---

## Choosing a Model & Host Ollama Tuning

On Apple Silicon, macOS, your apps, the Podman VM, model weights, and the Ollama KV cache all share unified memory:

| Mac Unified Memory | Suggested Model Size | Example `MODEL` | Suggested Context & KV Cache |
| :--- | :--- | :--- | :--- |
| 16 GB | 7B – 8B | `qwen2.5-coder:7b` | `16k – 32k` (`KV_CACHE_TYPE=q8_0`) |
| 24 GB | 14B | `qwen2.5-coder:14b` | `32k` (`KV_CACHE_TYPE=q8_0` if memory is tight) |
| 32 GB – 48 GB | 27B – 32B | `qwen3.8:27b` | `32k` with `KV_CACHE_TYPE=q8_0` (32 GB); `64k` (48 GB) |
| 64 GB – 96 GB | 27B – 35B (dense or sparse MoE) | `qwen3.8:27b` or `qwen4:35b-a3b` | `64k – 128k` (`f16`) |
| 128 GB+ | 125B+ sparse MoE (MLX-accelerated) | `qwen3.8-flash-next:125b-mlx` | `64k – 128k+` (supports up to `256k`; ~78 GB at `2 × 128k`) |

> [!TIP]
> **Running >75% RAM models on 64 GB – 512 GB Macs:** macOS caps Metal GPU wired memory at ~75% of RAM by default (~96 GB on a 128 GB Mac). See [`docs/APPLE_SILICON_MEMORY.md`](./docs/APPLE_SILICON_MEMORY.md) for safe per-Mac `iogpu.wired_limit_mb` sizing, `LaunchDaemon` persistence, and reset commands.

If macOS begins swapping under heavy context usage, lower the context length, enable `KV_CACHE_TYPE=q8_0`, or choose a smaller quantization/model.

### 1. Set Context Length in `Ollama.app` (Recommended)

Click the **Ollama** icon in the macOS menu bar → **Settings** and set the **Context length** slider (e.g., `32k`, `64k`, or `128k`). `Ollama.app` persists this across restarts and reboots automatically. *(Note: You can also override `num_ctx` per chat or per model inside Open WebUI's **Chat Controls → Advanced Params**.)*

### 2. Apply Flash Attention, KV Cache & Keep-Alive

The Makefile wraps [`scripts/ollama-host.sh`](./scripts/ollama-host.sh) to configure `Ollama.app` via `launchctl` and restart it cleanly (use `make restart-ollama` rather than manual `killall`, which can trigger [LaunchServices `error -600`](#open--a-ollama-fails-with-error--600)):

```bash
make ollama-config    # apply flash attention / KV cache / 30m keep-alive, clear stale context overrides, restart Ollama.app
make ollama-persist   # optional: install a LaunchAgent so memory settings survive macOS reboots
make ollama-status    # inspect active launchctl settings, GPU wired-memory limit, and loaded models (ollama ps)
```

| Variable | Default | Ollama Env Var | Description |
| :--- | :--- | :--- | :--- |
| `CONTEXT_LENGTH` | *(empty)* | `OLLAMA_CONTEXT_LENGTH` | Empty defers to the **Ollama.app Settings slider** (and clears old `launchctl` overrides). Set a token count only to override via `launchctl`. |
| `FLASH_ATTENTION` | `1` | `OLLAMA_FLASH_ATTENTION` | Faster, lower-memory attention on Apple Silicon (required for quantized KV caches). |
| `KV_CACHE_TYPE` | `f16` | `OLLAMA_KV_CACHE_TYPE` | KV cache precision: `f16` (full), `q8_0` (~50% KV memory, minimal quality impact), or `q4_0` (~25% KV memory). |
| `KEEP_ALIVE` | `30m` | `OLLAMA_KEEP_ALIVE` | How long Ollama keeps a model loaded in RAM after the last message (`10m`, `30m`, `1h`, `-1` for forever, or empty for Ollama's `5m` default). |

To free unified memory immediately after a session without quitting `Ollama.app`, run `ollama stop <model>` (or `make restart-ollama` to unload all models).

---

## Security, Privacy & Persistence

### Security & Privacy Controls

| Control | Implementation |
| :--- | :--- |
| **Loopback-only port binding** | `-p 127.0.0.1:3000:8080` binds Open WebUI strictly to your Mac's local loopback interface—invisible to other devices on Wi-Fi/LAN. |
| **Unauthenticated-LAN guard** | `make start` / `make restart` refuses to bind outside `127.0.0.1` while `WEBUI_AUTH=false`, preventing accidental unauthenticated network exposure. |
| **Zero host filesystem access** | No macOS host directories (`~`, `~/.ssh`, documents) are bind-mounted into the container—only the isolated `open-webui` Podman volume. |
| **Hardened container privileges** | Runs inside a rootless Podman VM with `--cap-drop=ALL` (all Linux capabilities dropped) and `--security-opt=no-new-privileges`. |
| **Strictly local inference & no telemetry** | Sets `ENABLE_OPENAI_API=false`, `SCARF_NO_ANALYTICS=true`, `DO_NOT_TRACK=true`, and `ANONYMIZED_TELEMETRY=false` by default. |

### What Persists & How to Reset

- **Saved chats, prompts, settings, and uploaded RAG documents** live in the `open-webui` Podman volume (`/app/backend/data`) and survive `make stop`, `make restart`, `make update`, and `make clean`.
- **Downloaded LLM weights** live on macOS in `~/.ollama/models`.

```bash
# Remove container and image while keeping all saved chats & settings
make clean

# Full reset: delete container AND wipe all saved Open WebUI chats/documents/settings
make clean-data

# Also remove persisted Ollama LaunchAgent and reset launchctl variables
make ollama-unpersist
launchctl unsetenv OLLAMA_CONTEXT_LENGTH OLLAMA_FLASH_ATTENTION OLLAMA_KV_CACHE_TYPE OLLAMA_KEEP_ALIVE
make restart-ollama
```

---

## Reference: Make Targets & Variables

### Make Targets

| Target | Description |
| :--- | :--- |
| `make help` | Show available targets and active configuration values (default target). |
| `make start` | Start Open WebUI in the background (`http://127.0.0.1:3000`) and wait until healthy. |
| `make stop` | Stop the running Open WebUI container (preserves saved chats & settings). |
| `make restart` | Recreate Open WebUI with current `Makefile` settings (preserves data volume). |
| `make update` | Pull the latest `IMAGE` from `ghcr.io` and recreate the container (preserves data volume). |
| `make open` | Open `http://127.0.0.1:3000` in your default macOS browser. |
| `make status` | Show Open WebUI container state, health check, data volume, and host Ollama status. |
| `make logs` | Stream live logs from the `open-webui` container (`Ctrl-C` to exit). |
| `make shell` | Open an interactive `bash` shell inside the running `open-webui` container. |
| `make pull` | Download `MODEL` onto host Ollama (`make pull MODEL=...`). |
| `make models` | List models currently downloaded on host Ollama. |
| `make check` | Verify Podman VM status, `Ollama.app` installation, container-to-Ollama bridge, and `MODEL`. |
| `make ollama-config` | Apply `FLASH_ATTENTION`, `KV_CACHE_TYPE`, `KEEP_ALIVE` (and optional `CONTEXT_LENGTH`) via `launchctl` and restart `Ollama.app`. |
| `make restart-ollama` | Cleanly quit and relaunch `Ollama.app` (avoids LaunchServices `error -600`). |
| `make ollama-persist` | Install a macOS LaunchAgent so host Ollama settings survive reboots. |
| `make ollama-unpersist` | Remove the LaunchAgent installed by `make ollama-persist`. |
| `make ollama-status` | Show `Ollama.app` status, `launchctl` variables, GPU wired-memory limit, and `ollama ps`. |
| `make clean` | Remove the `open-webui` container and image (preserves saved chats volume). |
| `make clean-data` | Remove the `open-webui` container **and** delete the `open-webui` persistent data volume. |

### Configuration Variables

Override any variable on the command line (e.g., `make restart PORT=8080 WEBUI_AUTH=true`):

| Variable | Default | Description |
| :--- | :--- | :--- |
| `PORT` | `3000` | Host port mapped to Open WebUI (`http://127.0.0.1:3000`). |
| `BIND_ADDR` | `127.0.0.1` | Host interface to bind (`127.0.0.1` for local-only; set `0.0.0.0` with `WEBUI_AUTH=true` for LAN access). |
| `WEBUI_AUTH` | `false` | Set `false` for single-user no-login mode on `localhost`, or `true` to enable user login/accounts. |
| `IMAGE` | `ghcr.io/open-webui/open-webui:main` | Open WebUI image tag (use `ghcr.io/open-webui/open-webui:slim` for a smaller ~1.5 GB image). |
| `ENABLE_OPENAI_API` | `false` | Set `true` if you also want to connect external OpenAI-compatible endpoints inside Open WebUI. |
| `MODEL` | `qwen3.8:27b` | Default Ollama model tag used by `make pull` and `make check`. |
| `CONTEXT_LENGTH` | *(empty)* | Optional `launchctl` context override (`ollama-*` targets); empty uses the `Ollama.app` slider. |
| `FLASH_ATTENTION` | `1` | Host Ollama Flash Attention flag (`ollama-*` targets). |
| `KV_CACHE_TYPE` | `f16` | Host Ollama KV cache precision: `f16`, `q8_0`, or `q4_0` (`ollama-*` targets). |
| `KEEP_ALIVE` | `30m` | Host Ollama model keep-alive duration in memory, e.g. `30m`, `1h`, `-1` (`ollama-*` targets). |

<details>
<summary><strong>Advanced & Internal Variables</strong> (container/volume names, runtime engine, ports)</summary>

| Variable | Default | Description |
| :--- | :--- | :--- |
| `ENGINE` | `podman` | Container runtime CLI (`podman` is the tested target). |
| `CONTAINER_NAME` | `open-webui` | Container name managed by `start` / `stop` / `restart` / `logs`. |
| `DATA_VOLUME` | `open-webui` | Named Podman volume storing SQLite DB, settings, and uploaded RAG files. |
| `DATA_PATH` | `/app/backend/data` | Container mount point for `DATA_VOLUME`. |
| `OLLAMA_PORT` | `11434` | Host Ollama listening port. |
| `OLLAMA_URL` | `http://host.containers.internal:11434` | Host Ollama endpoint as reached from inside the container. |
| `MIN_VM_MEM_MB` | `4096` | Recommended minimum Podman VM memory allocation (MB). |
| `ALLOW_UNAUTH_LAN` | `0` | Set to `1` only to bypass the `check-bind` safety guard when `WEBUI_AUTH=false` on non-loopback addresses. |

</details>

---

## Troubleshooting

### Open WebUI isn't reachable after a macOS reboot

Because Podman is daemonless, start the Podman Linux VM after rebooting your Mac and run `make start` (which starts your existing container and data volume):

```bash
podman machine start
make start
```
*(Optional: Podman Desktop's **Preferences → Start Podman Machine at Login** automates the VM step.)*

### Switching between `WEBUI_AUTH=false` and `WEBUI_AUTH=true`

Open WebUI records single-user vs. multi-user account state in its SQLite database on first boot:
- Switching `false` → `true`: Run `make restart WEBUI_AUTH=true`, then sign up on the login screen (the first account created becomes Admin, or if a default account exists, reset with `make clean-data` if you don't need old chat history).
- Switching `true` → `false` after accounts already exist: Open WebUI requires clearing existing user accounts (or running `make clean-data` followed by `make start`) to re-enter no-auth mode.

### Open WebUI shows no models or cannot reach Ollama

1. Verify Ollama is running on macOS: `curl http://localhost:11434/api/version` (or `make status`).
2. Run `make check` to test container-to-host connectivity over `http://host.containers.internal:11434`.
3. Download at least one model if `make models` is empty: `make pull`.
4. As a last resort if Podman's host bridge fails, bind Ollama to `0.0.0.0:11434`:
   ```bash
   launchctl setenv OLLAMA_HOST 0.0.0.0:11434
   make restart-ollama
   ```
   > [!CAUTION]
   > Binding to `0.0.0.0` exposes Ollama on your local network. Revert with `launchctl unsetenv OLLAMA_HOST && make restart-ollama`.

### Warning about Homebrew CLI-only `ollama` formula

If you ran `brew install ollama` instead of installing `Ollama.app`, `launchctl` GUI variables and `open -a Ollama` will not control the `brew services` daemon. Switch to `Ollama.app` (downloaded models in `~/.ollama` are preserved):

```bash
brew services stop ollama 2>/dev/null || true
brew uninstall ollama
brew install --cask ollama-app
open -a Ollama
```

### `open -a Ollama` fails with `error -600`

`killall Ollama` returns before `Ollama.app` finishes exiting, causing LaunchServices `error -600` on immediate relaunch. Always use `make restart-ollama`, which waits for all `Ollama` processes to terminate before reopening the app.

---

## Repository Structure

```text
open-webui-mac/
├── README.md                    # Architecture, setup, model sizing, security, reference
├── LICENSE                      # Apache License 2.0
├── Makefile                     # start / stop / restart / update / status / logs / pull / check / ollama-*
├── .gitignore                   # Ignores macOS metadata and log/backup files
├── docs/
│   └── APPLE_SILICON_MEMORY.md  # Advanced Apple Silicon GPU wired-memory sizing & LaunchDaemon guide
└── scripts/
    └── ollama-host.sh           # Host macOS helper for Ollama.app config, restart, status, and pull
```

---

## License

Licensed under the [Apache License, Version 2.0](./LICENSE).
