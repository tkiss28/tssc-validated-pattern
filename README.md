# Trusted Software Supply Chain (TSSC)

Finding a vulnerable dependency isn't the same as shipping a fix. Scanners
produce long lists; the expensive part is what follows — tracing which
dependency is actually responsible, finding a version that doesn't break
anything, writing the test that was never there, and walking the change
through review and promotion. Every step needs a person, so remediation
scales with the engineers you can spare rather than with the number of
findings, and the evidence auditors ask for gets reassembled by hand after
the fact.

This Validated Pattern turns a finding into a tested, signed update, and
produces the evidence as a by-product.

## How the pattern solves it

1. **Detect.** Every build produces an SBOM and uploads it to Red Hat Trusted
   Profile Analyzer, which continuously re-evaluates stored SBOMs as new
   advisories land — so a component becomes "newly vulnerable" without anyone
   rebuilding it.
2. **Decide.** An AI agent reads the findings, identifies the dependency
   actually responsible, and proposes a specific version, preferring packages
   from [Red Hat Lightwell](https://www.redhat.com/en/lightwell) over
   unvetted upstream releases.
3. **Remediate.** The agent applies the bump on a branch, generates unit,
   integration and functional tests for the affected code, and opens a merge
   request with its reasoning attached.
4. **Prove.** The rebuilt image is signed and recorded in a transparency log
   via Red Hat Trusted Artifact Signer, re-scanned, and its new SBOM uploaded.
5. **Promote.** A reviewer approves the GitOps merge request that moves the
   image through dev, qa and prod. Git records the decision.

See the [Maven repositories](components/artifactory/README.md) and
[advisory data](components/ops/README.md) for package and advisory sources.

## Architecture

```mermaid
flowchart LR
  subgraph SRC["Source and CI"]
    GL["GitLab<br/>(in-cluster)"]
    TK["OpenShift Pipelines<br/>Tekton + Pipelines as Code"]
  end

  subgraph SC["Supply-chain services"]
    QY["Quay<br/>registry"]
    TAS["RHTAS<br/>signing, transparency log"]
    TPA["RHTPA<br/>SBOM store, CVE analysis"]
    AF["Artifactory<br/>Maven proxy"]
  end

  AG["AI agent<br/>fix recommendation,<br/>test generation"]

  subgraph CD["GitOps delivery"]
    ARGO["Argo CD"]
    ENV["dev → qa → prod"]
  end

  subgraph PLAT["Platform services"]
    VA["Vault + External Secrets"]
    KC["Keycloak / RHBK"]
    ODF["ODF NooBaa (S3)"]
  end

  GL -->|push, merge request| TK
  TK -->|build, sign, push| QY
  TK --> TAS
  TK -->|SBOM| TPA
  TPA -->|findings| AG
  AG -->|issue + remediation MR| GL
  TK -->|image bump MR| GL
  GL -->|human-gated merge| ARGO
  ARGO --> ENV
  AF -.->|dependencies| TK
  VA -.->|credentials| TK
  KC -.->|OIDC| TPA
  ODF -.->|object storage| QY
  ODF -.-> TPA
```

Everything in the diagram is installed by the pattern. It needs no
pre-provisioned git server, registry, identity provider or object storage —
only an OpenShift cluster.

## Repository layout

- **Validated Patterns install:** [`values-global.yaml`](values-global.yaml)
  selects the `prod` variant. [`variants/prod/values-prod.yaml`](variants/prod/values-prod.yaml)
  lists what Argo CD deploys. This variant sets up all three demo environments;
  it is not the demo app's `prod` environment.
- **Platform charts:** [`components/`](components/) contains the local Helm
  charts for services such as GitLab, Quay, and Vault.
- **Shared workflows:** [`pipelines/`](pipelines/README.md) defines the Tekton
  Tasks, Pipelines, triggers, and runtime configuration for both demos.
  [`images/`](images/README.md) and [`agent-skills/`](agent-skills/README.md)
  hold the worker image build files and the agent playbooks' authoring copies.
- **Demo workloads:** [`apps/`](apps/README.md) contains the Lightwell Java
  demo and the Spring Boot banking example.

[`bootstrap/`](bootstrap/README.md) is the compatibility entry point for
existing RHDP Field Sourced Content (FSC) installs.
[`cluster/`](cluster/README.md) contains optional helpers from the older demo;
neither installation path requires them.

## Requirements

* An OpenShift cluster you have `cluster-admin` on. Validated on single-node
  OpenShift and on a 3-worker hosted control plane; nothing else needs to be
  pre-installed.
* A default StorageClass.
* An API key for an OpenAI-compatible LLM endpoint — the one credential the
  pattern cannot generate for itself. You seed it after install, see below.

## Installing

### As a Validated Pattern

```sh
git clone https://github.com/project-lightpath/tssc-validated-pattern
cd tssc-validated-pattern
./pattern.sh make install
```

Or create a `Pattern` custom resource pointing at this repository in the
OpenShift console using the Validated Patterns Operator.

Set `AI_API_KEY` in the local checkout's gitignored `.env`. From that checkout,
you can run the following in a separate Bash terminal while the install runs.
Export `KUBECONFIG` there to a file under `$HOME` for the target cluster.

The loop waits for the Vault pod, its token Secret, and the AI ExternalSecret
before running the seed command:

```bash
until oc -n vault wait --for=condition=Ready pod/vault-0 --timeout=10s &>/dev/null &&
  oc -n vault get secret vault-token &>/dev/null &&
  oc -n tssc-app-ci get externalsecret ai-agent-secret &>/dev/null &&
  ./pattern.sh make seed-ai-key; do
  sleep 5
done
```

Seeding is a deliberate manual step: the key is the only credential the
pattern does not generate for itself, and it never goes in Git. Run it any
time once the Vault pod is up — during or after the install. The components
that need the key retry until it appears.

### Uninstalling

Every operator `Subscription` the pattern creates carries
`argocd.argoproj.io/sync-options: Prune=false,Delete=false`. Argo therefore
leaves them behind when the pattern is deleted, which is deliberate: a
deleted Subscription orphans its ClusterServiceVersion, and an orphaned CSV
blocks the next install. Remove the Subscriptions and their CSVs by hand if
you really want the operators gone.

### Legacy: RHDP Field Sourced Content

> **For existing FSC deployments.** Use the Validated Pattern for new installs.
> **Never install both paths on the same cluster:** they manage the same components.

See the [RHDP order settings](bootstrap/README.md#install) for legacy installs.

## Quick Start

### Verify the install

```sh
oc get applications -A
```

For the pattern's applications in `vp-gitops`, look for `Synced` (the live
resources match Git) and `Healthy` (the resources are ready).

### Rerun CVE analysis

To reset the demo, close existing issues for the same app and CVE before
starting a new run. The example uses Spring Boot. For Lightwell, change
`APP` to `lightwell-java-demo-app`, `RUN_PREFIX` to `cve-analysis-lightwell-`,
and `SCM_SECRET` to `scm-auth-lightwell-secret`.

```sh
CLUSTER_DOMAIN=cluster.example.com  # Replace with your cluster domain, without apps.
APP=spring-boot-example-application
RUN_PREFIX=cve-analysis-spring-boot-
SCM_SECRET=scm-auth-secret

WORKSPACE_TEMPLATE=$(mktemp)
cat > "$WORKSPACE_TEMPLATE" <<'EOF'
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 5Gi
EOF

tkn pipeline start agentic-cve-analysis -n tssc-app-ci \
  --use-param-defaults \
  --prefix-name "$RUN_PREFIX" \
  --pipeline-timeout 3h \
  -p "component-name=$APP" \
  -p "git-url=https://gitlab-gitlab.apps.$CLUSTER_DOMAIN/development/$APP.git" \
  -p revision=main \
  -p "output-image=quay.apps.$CLUSTER_DOMAIN/tssc/$APP:analysis" \
  -p "git-host=gitlab-gitlab.apps.$CLUSTER_DOMAIN" \
  -p scm-provider=gitlab \
  -p "scm-secret-name=$SCM_SECRET" \
  -w "name=workspace,volumeClaimTemplateFile=$WORKSPACE_TEMPLATE" \
  -w name=maven-settings,secret=maven-settings \
  -w "name=git-auth,secret=$SCM_SECRET"
rm -- "$WORKSPACE_TEMPLATE"
```

### Sign in to the demo services

Most demo passwords come from Vault via External Secrets. The Automation
Orchestrator operator generates its own admin password, and RHTPA uses the
Keycloak demo user.

```sh
# GitLab root user
oc get secret tssc-gitlab-root-password -n gitlab -o jsonpath='{.data.password}' | base64 -d; echo

# Automation Orchestrator admin user
oc get secret automationorchestrator-demo-initial-admin-password \
  -n automation-orchestrator-operator-system \
  -o jsonpath='{.data.password}' | base64 -d; echo

# Artifactory admin user (trim off 'admin@*=')
oc get secret artifactory-admin -n artifactory -o jsonpath='{.data.password}' | base64 -d; echo

# RHTPA console (the "demo" Keycloak user)
oc get secret tssc-rhtpa-ui-password -n keycloak -o jsonpath='{.data.password}' | base64 -d; echo
```

Find the UI routes:

```sh
# GitLab
oc -n gitlab get route

# Automation Orchestrator
oc -n automation-orchestrator-operator-system get route

# Artifactory
oc -n artifactory get route

# RHTPA
oc -n trusted-profile-analyzer get route
```

To open the optional Vault UI, run `oc -n vault port-forward svc/vault 8200:8200`,
then visit <http://localhost:8200> and sign in using the token method:

```sh
oc -n vault get secret vault-token -o jsonpath='{.data.token}' | base64 -d
```

## Support

See [SUPPORT.md](SUPPORT.md) for reporting and response targets.
