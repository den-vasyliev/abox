help:
	@echo "Available targets:"
	@echo "  run        - Bootstrap the full environment (install tools, provision cluster)"
	@echo "  down       - Destroy the cluster and all resources"
	@echo "  push       - Bump patch version, tag, and push to trigger CI"
	@echo "  tools      - Install necessary tools only"
	@echo "  tofu       - Initialize OpenTofu"
	@echo "  apply      - Apply OpenTofu configuration"
	@echo "  seed       - Create the kagent/Substrate Secrets (CA pools, DB passwords, OPENAI_API_KEY)"
	@echo "  fix-egress - Repair nested-Docker egress (Codespaces) and verify nodes"
	@echo "  alwayson-xray  - Give alwayson its x-ray keys (XRAY_ADMIN_TOKEN=...)"
	@echo "  alwayson-publish - Build and push the alwayson image and chart"
	@echo "  studio     - Install the AX CLI and AX Studio and (re)start Studio on :8080"
	@echo "  demo       - Break demo-web (Deployment + Application); demo-fix repairs it, demo-down removes it"

run:
	@bash scripts/setup.sh

tools:
	@curl -fsSL https://get.opentofu.org/install-opentofu.sh | sh -s -- --install-method standalone
	@curl -sS https://webi.sh/k9s | bash
	@ARCH=$$(uname -m | sed 's/x86_64/amd64/;s/aarch64/arm64/'); \
	  OS=$$(uname -s | tr '[:upper:]' '[:lower:]'); \
	  curl -fsSLo /tmp/kind "https://kind.sigs.k8s.io/dl/v0.33.0/kind-$$OS-$$ARCH" && \
	  sudo install -m 0755 /tmp/kind /usr/local/bin/kind && rm -f /tmp/kind

seed:
	@bash scripts/seed.sh

fix-egress:
	@bash scripts/fix-egress.sh
	@bash scripts/fix-egress.sh verify abox

alwayson-xray:
	@bash scripts/alwayson-xray.sh

# Publishes ghcr.io/triageagent-dev/alwayson and charts/alwayson. Needs
# docker and helm signed in to ghcr.io. Bump VERSION for a new release, then
# alwayson/chart (version, image digest) and releases/alwayson.yaml.
VERSION      ?= 0.14.1
ALWAYSON_SRC ?= https://github.com/triageagent-dev/alwayson.git\#feat/temporal-demo
alwayson-publish:
	docker build --platform linux/amd64 --build-context alwayson=$(ALWAYSON_SRC) -t ghcr.io/triageagent-dev/alwayson:$(VERSION) alwayson/image
	docker push ghcr.io/triageagent-dev/alwayson:$(VERSION)
	helm package alwayson/chart --version $(VERSION) -d /tmp
	helm push /tmp/alwayson-$(VERSION).tgz oci://ghcr.io/triageagent-dev/charts

tofu:
	@cd bootstrap && tofu init

apply:
	@cd bootstrap && tofu apply -auto-approve

down:
	@cd bootstrap && tofu destroy -auto-approve

push:
	@git fetch origin --tags --force
	$(eval TAG=$(shell git tag --list 'v*' | sort -V | tail -1 | sed 's/^v//' || echo "0.0.0"))
	$(eval MAJOR=$(shell echo $(TAG) | cut -d. -f1))
	$(eval MINOR=$(shell echo $(TAG) | cut -d. -f2))
	$(eval PATCH=$(shell echo $(TAG) | cut -d. -f3))
	$(eval NEW_TAG=v$(MAJOR).$(MINOR).$(shell echo $$(($(PATCH)+1))))
	@git tag $(NEW_TAG)
	@git push origin main $(NEW_TAG)
	@echo "Tagged and pushed $(NEW_TAG)"

studio:
	@bash scripts/ax.sh

# The demo (alwayson/demo/demo-web.yaml): break it, fix it, remove it.
demo:
	kubectl apply -f alwayson/demo/demo-web.yaml

demo-fix:
	kubectl -n default set image deployment/demo-web nginx=nginx:1.27

demo-down:
	kubectl delete -f alwayson/demo/demo-web.yaml --ignore-not-found

# Self-correction (alwayson --rsi-mode): run a pass now, list the rules, and
# approve or reject a proposed one (make rsi-approve ID=r1).
RSI = kubectl -n temporal exec deploy/temporal -- temporal workflow

rsi:
	$(RSI) signal -w alwayson-rsi-loop --name now

rsi-rules:
	$(RSI) query -w alwayson-rsi-loop --name rules

rsi-approve:
	$(RSI) signal -w alwayson-rsi-loop --name decide --input '{"ID":"$(ID)","Approve":true}'

rsi-reject:
	$(RSI) signal -w alwayson-rsi-loop --name decide --input '{"ID":"$(ID)","Approve":false}'

.PHONY: alwayson-xray alwayson-publish studio demo demo-fix demo-down rsi rsi-rules rsi-approve rsi-reject

# Open every page of the demo (run in the codespace).
ui:
	@bash scripts/ui.sh
