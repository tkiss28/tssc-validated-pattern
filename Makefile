include Makefile-common
# Kind, kubectl, Kubernetes node image, and Tekton versions used by the local
# and GitHub Actions integration-test bootstrap.
KIND_VERSION ?= v0.33.0
KUBECTL_VERSION ?= v1.37.0
KIND_NODE_IMAGE ?= kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5
TEKTON_PIPELINES_VERSION ?= v1.18.0

KIND_CLUSTER_NAME ?= ssc-demo-integration
KIND_PROVIDER ?= docker
INTEGRATION_NAMESPACE ?=
INTEGRATION_BIN_DIR ?= /tmp/ssc-demo-integration/bin
KUBECTL_CONTEXT ?=
TEST ?= --all

.PHONY: kind-integration-install-tools kind-integration-bootstrap kind-integration-test kind-integration-down integration-test integration-test-all

## Install pinned Kind and kubectl binaries under INTEGRATION_BIN_DIR.
kind-integration-install-tools:
	@KIND_VERSION="$(KIND_VERSION)" \
	 KUBECTL_VERSION="$(KUBECTL_VERSION)" \
	 INTEGRATION_BIN_DIR="$(INTEGRATION_BIN_DIR)" \
	 GITHUB_PATH="$(GITHUB_PATH)" \
	 bash pipelines/tests/kind/install-tools.sh

## Create the isolated Kind cluster and install upstream Tekton Pipelines.
kind-integration-bootstrap:
	@PATH="$(INTEGRATION_BIN_DIR):$$PATH" \
	 KIND_CLUSTER_NAME="$(KIND_CLUSTER_NAME)" \
	 KIND_PROVIDER="$(KIND_PROVIDER)" \
	 KIND_NODE_IMAGE="$(KIND_NODE_IMAGE)" \
	 TEKTON_PIPELINES_VERSION="$(TEKTON_PIPELINES_VERSION)" \
	 bash pipelines/tests/kind/bootstrap.sh up

## Run the integration suite on Kind, or select a case with TEST.
kind-integration-test: KUBECTL_CONTEXT = kind-$(KIND_CLUSTER_NAME)
kind-integration-test: integration-test

## Run the integration suite on KUBECTL_CONTEXT, or select a case with TEST.
integration-test-all: override TEST := --all
integration-test integration-test-all:
	@PATH="$(INTEGRATION_BIN_DIR):$$PATH" \
	 KUBECTL_CONTEXT="$(KUBECTL_CONTEXT)" \
	 INTEGRATION_NAMESPACE="$(INTEGRATION_NAMESPACE)" \
	 bash pipelines/tests/run.sh "$(TEST)"

.PHONY: chart-test
chart-test: ## Run the component charts' Python tests (renders with helm, no cluster)
	@for d in components/*/tests; do \
	  python3 -m unittest discover -s "$$d" -t "$$d" || exit 1; \
	done

# The AI key is the one credential the vault-secrets Job never generates, so
# on clusters where no deployer injects it (the SNO route) it is seeded here.
VAULT_NAMESPACE ?= vault
VAULT_PATH_PREFIX ?= tssc-validated-pattern
PIPELINE_NAMESPACE ?= tssc-app-ci

# AI_BASE_URL / AI_MODEL are optional overrides of the committed defaults in
# pipelines/config/ai-agent-config.yaml. Patching the live ConfigMap sticks:
# the tekton-config Application ignores differences on /data/AI_BASE_URL and
# /data/AI_MODEL, so Argo's selfHeal leaves them alone. It only sticks while
# ai.apiUrl / ai.model stay EMPTY in the variant values -- a non-empty value
# makes the tekton-cluster-defaults Job re-patch the ConfigMap on every sync.
.PHONY: seed-ai-key
seed-ai-key: ## Seed AI_API_KEY, and optionally AI_BASE_URL / AI_MODEL (environment or gitignored .env)
	@if [ -f .env ]; then . ./.env; fi; \
	test -n "$$AI_API_KEY" || { echo "ERROR: AI_API_KEY not set — export it or put it in a gitignored .env (see .env.example)"; exit 1; }; \
	VPOD=$$(oc get pod -n $(VAULT_NAMESPACE) -l app.kubernetes.io/name=vault -o name | head -1 | cut -d/ -f2); \
	test -n "$$VPOD" || { echo "ERROR: no Vault pod found in ns $(VAULT_NAMESPACE)"; exit 1; }; \
	TOKEN=$$(oc get secret -n $(VAULT_NAMESPACE) vault-token -o jsonpath='{.data.token}' | base64 -d); \
	printf '%s' "$$AI_API_KEY" | oc exec -i -n $(VAULT_NAMESPACE) $$VPOD -- \
	  env VAULT_TOKEN="$$TOKEN" vault kv put secret/$(VAULT_PATH_PREFIX)/ai-api-key api-key=- >/dev/null; \
	oc annotate externalsecret -n $(PIPELINE_NAMESPACE) ai-agent-secret reconcile.external-secrets.io/force-sync=$$(date +%s) --overwrite >/dev/null 2>&1 || true; \
	echo "seeded ai-api-key in Vault; ai-agent-secret refresh triggered (ESO picks it up within a minute or two)"; \
	if [ -n "$$AI_BASE_URL" ] || [ -n "$$AI_MODEL" ]; then \
	  [ -z "$$AI_BASE_URL" ] || oc patch configmap ai-agent-config -n $(PIPELINE_NAMESPACE) --type merge \
	    -p "{\"data\":{\"AI_BASE_URL\":\"$$AI_BASE_URL\"}}" >/dev/null || exit 1; \
	  [ -z "$$AI_MODEL" ] || oc patch configmap ai-agent-config -n $(PIPELINE_NAMESPACE) --type merge \
	    -p "{\"data\":{\"AI_MODEL\":\"$$AI_MODEL\"}}" >/dev/null || exit 1; \
	  echo "patched ai-agent-config: $${AI_BASE_URL:+AI_BASE_URL=$$AI_BASE_URL }$${AI_MODEL:+AI_MODEL=$$AI_MODEL}"; \
	  echo "only TaskRuns started from now on pick this up"; \
	fi

## Delete only the Kind cluster used by these integration checks.
kind-integration-down:
	@PATH="$(INTEGRATION_BIN_DIR):$$PATH" \
	 KIND_CLUSTER_NAME="$(KIND_CLUSTER_NAME)" \
	 KIND_PROVIDER="$(KIND_PROVIDER)" \
	 bash pipelines/tests/kind/bootstrap.sh down
