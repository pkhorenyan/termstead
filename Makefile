# Keep Xcode and the shared lab desktops sequential even under make -j.
.NOTPARALLEL:
.PHONY: help setup generate build run clean-run lab lab-down run-lab setup-s3 lab-s3 \
        test test-s3 test-vault test-vault-expiry test-all test-vnc screenshots release-check

PYTHON ?= python3
S3_PYTHON = build/s3-venv/bin/python
S3_RUN = $(S3_PYTHON) TestLab/run-s3-tests.py
APP = build/Build/Products/Release/Termstead.app
SHOT ?= open
export SHOT SUITE

# Keep verbose Docker and clipboard runs out of the main transcript.
define logged
	@mkdir -p build/workflow-logs
	@echo "$(1) · build/workflow-logs/$(1).log"
	@umask 077; $(2) >build/workflow-logs/$(1).log 2>&1 || { status=$$?; tail -n 25 build/workflow-logs/$(1).log; exit $$status; }
endef

help: ## Show development commands
	@awk -F ':.*## ' '/^[a-z0-9-]+:.*## / {printf "  make %-14s %s\n", $$1, $$2}' Makefile

generate: ## Refresh the generated Xcode project
	@mkdir -p build
	@xcodegen generate --use-cache --cache-path build/xcodegen.cache

setup: generate ## Prepare Xcode and the native RDP/VNC dependencies
	@scripts/build-rdp-deps.sh
	@scripts/build-vnc-deps.sh
	@bash scripts/build-kubectl.sh

build: setup ## Build the Release app
	@xcodebuild -quiet -project Termstead.xcodeproj -scheme Termstead -configuration Release \
		-destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath build build
	@echo "Built $(APP)"

run: build ## Open Release with an in-memory sample tree
	@open -n "$(APP)" --args -sb-sample YES

clean-run: build ## Open Release with an empty in-memory session tree
	@open -n "$(APP)" --args -sb-route empty

lab: ## Start and seed Docker services, including Vault
	$(call logged,lab,TestLab/lab.sh up)
	@echo "Docker lab ready. Use make lab-down to remove the containers."

lab-down: ## Stop and remove the Docker lab containers
	@TestLab/lab.sh down

run-lab: build lab ## Start Docker and open Release with sample sessions
	@open -n "$(APP)" --args -sb-sample YES

setup-s3: ## Prepare the isolated Python environment for S3
	@test -x $(S3_PYTHON) || $(PYTHON) -m venv build/s3-venv
	@$(S3_PYTHON) -c 'import moto.server, asyncssh, boto3' 2>/dev/null || \
		$(S3_PYTHON) -m pip install 'moto[server]' asyncssh

lab-s3: setup-s3 ## Run the interactive S3 fixture until Ctrl-C
	@$(S3_PYTHON) TestLab/s3.py

test: setup ## Run tests without provisioning labs, optionally SUITE=S3Tests
	@$(PYTHON) scripts/test.py local

test-s3: setup setup-s3 ## Run S3Tests with disposable storage, jump and fault routes
	@$(S3_RUN) $(S3_PYTHON) scripts/test.py s3

test-vault: setup lab ## Run Vault login, certificate, reconnect and OIDC checks
	@$(PYTHON) scripts/test.py vault

test-vault-expiry: setup lab ## Open the browser twice to verify OIDC and SSH certificate renewal
	@TestLab/oidc.sh --expiry

test-vnc: setup lab ## Exercise the Linux file clipboard directly and via bastion
	@$(PYTHON) -B TestLab/vnc/test_clipboard.py
	$(call logged,vnc-direct,$(PYTHON) TestLab/vnc/test.py)
	$(call logged,vnc-bastion,$(PYTHON) TestLab/vnc/test.py --via-bastion)
	@echo "Linux clipboard checks passed directly and via bastion."

test-all: test-integrated test-vnc ## Run the full local suite with Docker, S3 and clipboard fixtures

.PHONY: test-integrated
test-integrated: setup setup-s3 lab
	@$(S3_RUN) $(S3_PYTHON) TestLab/remote_clipboard.py $(S3_PYTHON) scripts/test.py all

screenshots: build lab ## Stage the demo and open a capture window (SHOT=open|panes|desktop|files|session)
	@case "$$SHOT" in open|panes|desktop|files|session) ;; *) echo "Unknown SHOT"; exit 2;; esac
	@TestLab/screenshots/shoot.sh stage
	@case "$$SHOT" in \
		files) TestLab/screenshots/shoot.sh open -sb-sidebar files ;; \
		session) TestLab/screenshots/shoot.sh open -sb-route sessionSettings -sb-session staging-app ;; \
		*) TestLab/screenshots/shoot.sh "$$SHOT" ;; esac

release-check: build test-all ## Check Release and run local tests without signing a distribution or publishing
	@git diff --check HEAD
	@codesign --verify --deep --strict "$(APP)"
	@echo "Local checks passed. Check skipped tests before preparing a release."

.PHONY: run-serial test-serial
run-serial: build ## Open the simulated switch console until Ctrl-C
	@$(PYTHON) TestLab/serial.py

test-serial: build ## Check serial I/O, exclusive access and tab reconnects
	@$(PYTHON) TestLab/serial.py --test
	@SUITE=SerialTests $(PYTHON) scripts/test.py local
