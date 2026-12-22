# ==============================================================================
# Makefile: Open WebUI in a rootless Podman container on macOS + native Ollama
# ==============================================================================

SHELL := /bin/bash

ROOT_DIR       := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))

# Container & Open WebUI settings (override on CLI, e.g. make start PORT=8080)
ENGINE         ?= podman
IMAGE          ?= ghcr.io/open-webui/open-webui:main
CONTAINER_NAME ?= open-webui
DATA_VOLUME    ?= open-webui
DATA_PATH      ?= /app/backend/data
BIND_ADDR      ?= 127.0.0.1
PORT           ?= 3000
WEBUI_AUTH     ?= false
ENABLE_OPENAI_API ?= false
ALLOW_UNAUTH_LAN  ?= 0

# Host Ollama settings
MODEL          ?= qwen3.8:27b
OLLAMA_PORT    ?= 11434
OLLAMA_URL     ?= http://host.containers.internal:$(OLLAMA_PORT)

# Host Ollama tuning (applied on macOS via launchctl; see make ollama-config).
# CONTEXT_LENGTH is empty by default so the Ollama.app Settings slider decides
# the context window; set it (e.g. CONTEXT_LENGTH=131072) to override via launchctl.
CONTEXT_LENGTH  ?=
FLASH_ATTENTION ?= 1
KV_CACHE_TYPE   ?= f16
KEEP_ALIVE      ?= 30m
OLLAMA_HOST_ENV  = CONTEXT_LENGTH="$(CONTEXT_LENGTH)" FLASH_ATTENTION="$(FLASH_ATTENTION)" KV_CACHE_TYPE="$(KV_CACHE_TYPE)" KEEP_ALIVE="$(KEEP_ALIVE)" OLLAMA_PORT="$(OLLAMA_PORT)"
OLLAMA_HELPER    = $(OLLAMA_HOST_ENV) "$(ROOT_DIR)/scripts/ollama-host.sh"

ROOTLESS       ?= $(shell $(ENGINE) info --format '{{.Host.Security.Rootless}}' 2>/dev/null | grep -E '^(true|false)$$')
MIN_VM_MEM_MB  ?= 4096

PORT_MAPPING    = $(if $(BIND_ADDR),$(BIND_ADDR):$(PORT):8080,$(PORT):8080)
LOCAL_URL       = http://$(if $(filter 0.0.0.0,$(BIND_ADDR)),localhost,$(if $(BIND_ADDR),$(BIND_ADDR),localhost)):$(PORT)

RUN_FLAGS = \
	-d \
	--name "$(CONTAINER_NAME)" \
	--restart always \
	--cap-drop=ALL \
	--security-opt=no-new-privileges \
	-p "$(PORT_MAPPING)" \
	-v "$(DATA_VOLUME):$(DATA_PATH)" \
	-e OLLAMA_BASE_URL="$(OLLAMA_URL)" \
	-e WEBUI_AUTH="$(WEBUI_AUTH)" \
	-e ENABLE_OPENAI_API="$(ENABLE_OPENAI_API)" \
	-e SCARF_NO_ANALYTICS="true" \
	-e DO_NOT_TRACK="true" \
	-e ANONYMIZED_TELEMETRY="false"

# Color formatting
CYAN   := \033[36m
GREEN  := \033[32m
YELLOW := \033[33m
RED    := \033[31m
RESET  := \033[0m

.DEFAULT_GOAL := help
.PHONY: help start stop restart update status logs open shell \
	pull models check check-engine check-bind check-ollama \
	ollama-config restart-ollama ollama-persist ollama-unpersist ollama-status \
	clean clean-data

## help: Show available targets and current configuration
help:
	@echo -e "$(CYAN)Open WebUI container (macOS + Podman + host Ollama)$(RESET)"
	@echo ""
	@echo "Usage:"
	@echo "  make <target> [PORT=3000] [WEBUI_AUTH=false|true] [MODEL=<ollama-model>] [IMAGE=<image>]"
	@echo ""
	@echo "Current settings:"
	@echo "  URL=$(LOCAL_URL) (bind=$(PORT_MAPPING), WEBUI_AUTH=$(WEBUI_AUTH))"
	@echo "  IMAGE=$(IMAGE) (container=$(CONTAINER_NAME), volume=$(DATA_VOLUME))"
	@echo "  OLLAMA_URL=$(OLLAMA_URL) (default MODEL=$(MODEL))"
	@echo "  CONTEXT_LENGTH=$(if $(CONTEXT_LENGTH),$(CONTEXT_LENGTH),<Ollama app setting>) FLASH_ATTENTION=$(FLASH_ATTENTION) KV_CACHE_TYPE=$(KV_CACHE_TYPE) KEEP_ALIVE=$(if $(KEEP_ALIVE),$(KEEP_ALIVE),<Ollama 5m default>)"
	@echo ""
	@echo "Targets:"
	@awk '/^## / { sub(/^## /, ""); sep = index($$0, ": "); printf "  %-18s %s\n", substr($$0, 1, sep - 1), substr($$0, sep + 2) }' $(MAKEFILE_LIST)

# Guard against accidentally exposing an unauthenticated Open WebUI instance on LAN/Wi-Fi.
check-bind:
	@if [ "$(WEBUI_AUTH)" = "false" ] && [ "$(ALLOW_UNAUTH_LAN)" != "1" ]; then \
		case "$(BIND_ADDR)" in \
			127.0.0.1|localhost|::1) ;; \
			*) \
				echo -e "$(RED)Error: Refusing to bind unauthenticated Open WebUI (WEBUI_AUTH=false) to '$(BIND_ADDR)'.$(RESET)" >&2; \
				echo "  Keep BIND_ADDR=127.0.0.1 for local-only use, or enable login with: make restart BIND_ADDR=$(BIND_ADDR) WEBUI_AUTH=true" >&2; \
				exit 1 ;; \
		esac; \
	fi

define wait_healthy
	@echo -e "$(CYAN)Waiting for Open WebUI to finish starting at $(LOCAL_URL) ...$(RESET)"
	@ready=0; \
	for _ in $$(seq 1 60); do \
		if curl -fsS --max-time 2 "$(LOCAL_URL)/health" >/dev/null 2>&1; then \
			ready=1; \
			break; \
		fi; \
		sleep 1; \
	done; \
	if [ "$$ready" -eq 1 ]; then \
		echo -e "$(GREEN)✓$(RESET) Open WebUI is ready at $(CYAN)$(LOCAL_URL)$(RESET)"; \
	else \
		echo -e "$(YELLOW)Warning: Open WebUI is still initializing (first boot migrations can take ~30-60s).$(RESET)"; \
		echo "  Follow progress with: make logs"; \
	fi
endef

## start: Start Open WebUI in the background (creates container on first run)
start: check-engine check-bind
	@if $(ENGINE) container exists "$(CONTAINER_NAME)" 2>/dev/null; then \
		running="$$($(ENGINE) inspect --format '{{.State.Running}}' "$(CONTAINER_NAME)" 2>/dev/null || echo false)"; \
		if [ "$$running" = "true" ]; then \
			echo -e "$(GREEN)✓$(RESET) '$(CONTAINER_NAME)' is already running at $(CYAN)$(LOCAL_URL)$(RESET)"; \
			echo "  (To apply changed PORT / WEBUI_AUTH / IMAGE settings, run: make restart)"; \
		else \
			echo -e "$(CYAN)Starting existing container '$(CONTAINER_NAME)'...$(RESET)"; \
			$(ENGINE) start "$(CONTAINER_NAME)" >/dev/null; \
		fi; \
	else \
		echo -e "$(CYAN)Creating and starting '$(CONTAINER_NAME)' from $(IMAGE)...$(RESET)"; \
		$(ENGINE) run $(RUN_FLAGS) "$(IMAGE)" >/dev/null; \
	fi
	$(wait_healthy)

## stop: Stop the running Open WebUI container (preserves saved chats & settings)
stop: check-engine
	@if $(ENGINE) container exists "$(CONTAINER_NAME)" 2>/dev/null; then \
		$(ENGINE) stop "$(CONTAINER_NAME)" >/dev/null && \
		echo -e "$(GREEN)✓$(RESET) Stopped '$(CONTAINER_NAME)' (data preserved in volume '$(DATA_VOLUME)')."; \
	else \
		echo -e "$(YELLOW)Container '$(CONTAINER_NAME)' does not exist.$(RESET)"; \
	fi

## restart: Recreate Open WebUI with current Makefile settings (preserves data volume)
restart: check-engine check-bind
	@if $(ENGINE) container exists "$(CONTAINER_NAME)" 2>/dev/null; then \
		echo -e "$(CYAN)Removing old container '$(CONTAINER_NAME)' (keeping volume '$(DATA_VOLUME)')...$(RESET)"; \
		$(ENGINE) rm -f "$(CONTAINER_NAME)" >/dev/null; \
	fi
	@echo -e "$(CYAN)Starting '$(CONTAINER_NAME)' with current settings...$(RESET)"
	@$(ENGINE) run $(RUN_FLAGS) "$(IMAGE)" >/dev/null
	$(wait_healthy)

## update: Pull the latest Open WebUI image and recreate the container (preserves data)
update: check-engine check-bind
	@echo -e "$(CYAN)Pulling latest $(IMAGE)...$(RESET)"
	@$(ENGINE) pull "$(IMAGE)"
	@$(MAKE) --no-print-directory restart

## open: Open Open WebUI in your default macOS browser
open:
	@open "$(LOCAL_URL)"

## logs: Stream live logs from the Open WebUI container (Ctrl-C to exit)
logs: check-engine
	@$(ENGINE) logs -f "$(CONTAINER_NAME)"

## shell: Open an interactive bash shell inside the running Open WebUI container
shell: check-engine
	@$(ENGINE) exec -it "$(CONTAINER_NAME)" bash

## status: Show Open WebUI container state, health, volume, and host Ollama status
status: check-engine
	@echo ""
	@echo -e "$(CYAN)Open WebUI container:$(RESET)"
	@if $(ENGINE) container exists "$(CONTAINER_NAME)" 2>/dev/null; then \
		$(ENGINE) ps -a --filter "name=^$(CONTAINER_NAME)$$" --format "  Name: {{.Names}}  Status: {{.Status}}  Ports: {{.Ports}}"; \
		if curl -fsS --max-time 2 "$(LOCAL_URL)/health" >/dev/null 2>&1; then \
			echo -e "  $(GREEN)✓$(RESET) Health check passing at $(CYAN)$(LOCAL_URL)$(RESET)"; \
		else \
			echo -e "  $(YELLOW)!$(RESET) Health endpoint not responding at $(LOCAL_URL)/health"; \
		fi; \
	else \
		echo "  (not created yet — run: make start)"; \
	fi
	@echo ""
	@echo -e "$(CYAN)Persistent data volume:$(RESET)"
	@if $(ENGINE) volume exists "$(DATA_VOLUME)" 2>/dev/null; then \
		echo -e "  $(GREEN)✓$(RESET) Volume '$(DATA_VOLUME)' exists"; \
	else \
		echo "  (volume '$(DATA_VOLUME)' will be created on first 'make start')"; \
	fi
	@echo ""
	@$(OLLAMA_HELPER) status

## pull: Download MODEL onto host Ollama (e.g. make pull MODEL=qwen3.8:27b)
pull:
	@$(OLLAMA_HELPER) pull "$(MODEL)"

## models: List models currently downloaded on host Ollama
models:
	@curl -fsS --max-time 5 "http://localhost:$(OLLAMA_PORT)/api/tags" \
		| python3 -c 'import json,sys; [print(m["name"]) for m in json.load(sys.stdin).get("models",[])]' \
		|| { echo -e "$(RED)Could not reach Ollama on localhost:$(OLLAMA_PORT). Run 'make check'.$(RESET)"; exit 1; }

## check: Verify Podman VM, Ollama.app, container-to-Ollama bridge, and MODEL
check: check-engine check-bind check-ollama
	@echo -e "$(GREEN)All checks passed. Run 'make start' and open $(LOCAL_URL).$(RESET)"

check-engine:
	@command -v $(ENGINE) >/dev/null || { \
		echo -e "$(RED)Error: '$(ENGINE)' not found. Install Podman ('brew install podman' or Podman Desktop) — see README.md.$(RESET)"; \
		exit 1; \
	}
	@if ! $(ENGINE) info >/dev/null 2>&1; then \
		if [ "$$($(ENGINE) machine list --format '{{.Name}}' 2>/dev/null | wc -l | tr -d ' ')" = "0" ]; then \
			echo -e "$(RED)Error: No Podman machine exists yet. Initialize and start one:$(RESET)"; \
			echo "  podman machine init --memory $(MIN_VM_MEM_MB) && podman machine start"; \
		else \
			echo -e "$(RED)Error: Cannot connect to Podman. Start the Podman machine:$(RESET)"; \
			echo "  podman machine start"; \
		fi; \
		exit 1; \
	fi
	@echo -e "$(GREEN)✓$(RESET) $(ENGINE) is running (rootless=$(ROOTLESS))"

check-ollama:
	@$(OLLAMA_HELPER) check-install
	@curl -fsS --max-time 5 "http://localhost:$(OLLAMA_PORT)/api/version" >/dev/null \
		&& echo -e "$(GREEN)✓$(RESET) Ollama is running on macOS (localhost:$(OLLAMA_PORT))" \
		|| { echo -e "$(RED)Error: Ollama is not responding on localhost:$(OLLAMA_PORT). Start Ollama.app (or run 'make restart-ollama').$(RESET)"; exit 1; }
	@if $(ENGINE) image exists "$(IMAGE)" 2>/dev/null; then \
		probe_img="$(IMAGE)"; \
	else \
		echo -e "$(CYAN)Pulling $(IMAGE) for container connectivity check...$(RESET)"; \
		$(ENGINE) pull "$(IMAGE)"; \
		probe_img="$(IMAGE)"; \
	fi; \
	$(ENGINE) run --rm --entrypoint python3 "$$probe_img" \
		-c "import urllib.request; urllib.request.urlopen('$(OLLAMA_URL)/api/version', timeout=5).read()" >/dev/null \
		&& echo -e "$(GREEN)✓$(RESET) Container can reach host Ollama at $(OLLAMA_URL)" \
		|| { echo -e "$(RED)Error: Container cannot reach $(OLLAMA_URL). See 'Troubleshooting' in README.md.$(RESET)"; exit 1; }
	@curl -fsS "http://localhost:$(OLLAMA_PORT)/api/tags" \
		| python3 -c 'import json,sys; m=sys.argv[1]; models=json.load(sys.stdin).get("models",[]); sys.exit(0 if any(x.get("name")==m or x.get("model")==m for x in models) else 1)' "$(MODEL)" \
		&& echo -e "$(GREEN)✓$(RESET) Model '$(MODEL)' is available on host Ollama" \
		|| { echo -e "$(YELLOW)Warning: Model '$(MODEL)' not found on host Ollama. Run 'make pull MODEL=$(MODEL)' or check 'make models'.$(RESET)"; exit 1; }

## ollama-config: Set host Ollama flash attention / KV cache / keep-alive (and optional CONTEXT_LENGTH), restart Ollama
ollama-config:
	@$(OLLAMA_HELPER) config
	@$(OLLAMA_HELPER) restart

## restart-ollama: Cleanly quit and relaunch host Ollama.app
restart-ollama:
	@$(OLLAMA_HELPER) restart

## ollama-persist: Persist host Ollama settings across macOS reboots (LaunchAgent)
ollama-persist:
	@$(OLLAMA_HELPER) persist

## ollama-unpersist: Remove the LaunchAgent created by ollama-persist
ollama-unpersist:
	@$(OLLAMA_HELPER) unpersist

## ollama-status: Show host Ollama settings, GPU wired-memory limit, and active models
ollama-status:
	@$(OLLAMA_HELPER) status

## clean: Stop/remove the Open WebUI container and image (keeps saved chats volume)
clean: check-engine
	@$(ENGINE) rm -f "$(CONTAINER_NAME)" 2>/dev/null || true
	@$(ENGINE) rmi -f "$(IMAGE)" 2>/dev/null || true
	@echo -e "$(GREEN)✓$(RESET) Removed container '$(CONTAINER_NAME)' and image '$(IMAGE)' (volume '$(DATA_VOLUME)' preserved)."

## clean-data: Delete the Open WebUI container AND persistent data volume (wipes all chats & settings)
clean-data: check-engine
	@$(ENGINE) rm -f "$(CONTAINER_NAME)" 2>/dev/null || true
	@$(ENGINE) volume rm -f "$(DATA_VOLUME)" 2>/dev/null || true
	@echo -e "$(GREEN)✓$(RESET) Removed container '$(CONTAINER_NAME)' and persistent volume '$(DATA_VOLUME)'."
