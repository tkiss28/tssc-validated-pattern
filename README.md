# Trusted Software Supply Chain (TSSC)

Finding a vulnerable dependency isn't the same as shipping a fix. A scanner
produces a list; someone still has to trace which dependency is responsible,
pick a version that doesn't break anything, write the test that was never there,
and walk the change through review and promotion. Then the audit trail (image,
signature, approval) gets reassembled by hand after the fact.

This Validated Pattern turns a finding into a tested, signed update, and
produces that audit trail as a by-product. Patched packages are sourced from
[Red Hat Lightwell](https://www.redhat.com/en/lightwell) and upstream (Maven
Central).

## How the pattern solves it

1. **Detect.** Every build produces an SBOM and uploads it to Red Hat Trusted
   Profile Analyzer, which continuously re-evaluates stored SBOMs as new
   advisories land, so a component becomes "newly vulnerable" without anyone
   rebuilding it.
2. **Decide.** An AI agent reads the findings, identifies the dependency
   actually responsible, and proposes a specific version, preferring packages
   from [Red Hat Lightwell](https://www.redhat.com/en/lightwell) over unvetted
   upstream releases.
3. **Remediate.** The agent opens one GitLab issue per fixable CVE, carrying its
   reasoning. A human approves the pick: Automation Orchestrator ranks the open
   issues and comments `/remediate` on the chosen one. The agent then applies
   the bump on a branch, generates unit, integration and functional tests for
   the affected code, and opens a merge request.
4. **Prove.** The rebuilt image is signed and recorded in a transparency log via
   Red Hat Trusted Artifact Signer, re-scanned, and its new SBOM uploaded.
5. **Promote.** dev auto-promotes from CI; the qa and prod GitOps merge requests
   wait for a reviewer. Git records the decision.

See the [Maven repositories](components/artifactory/README.md) and
[advisory data](components/ops/README.md) for package and advisory sources.

## Architecture

Three pipelines carry the loop. `ci-build-publish` runs on every push;
`agentic-cve-analysis` runs on its own cadence and does its own build and SBOM
upload before it scans; `agentic-cve-remediation` runs when a human comments
`/remediate` on one of the issues the analysis opened.

```mermaid
flowchart TB
  PUSH(["Push to the app repo<br/>PaC webhook"])

  subgraph CIP["ci-build-publish (every push)"]
    direction LR
    C1["build"] --> C2["sign + push<br/>Quay, RHTAS log"] --> C3["upload SBOM<br/>RHTPA"] --> C4["finally:<br/>bump dev values"]
  end

  CADENCE(["Started by hand or<br/>by the Orchestrator"])

  subgraph ANA["agentic-cve-analysis (own cadence)"]
    direction LR
    A1["build + SBOM"] --> A2["RHTPA scan +<br/>remediation report"] --> A3["Conforma<br/>must-fix"] --> A4["AI picks a<br/>fixed version"] --> A5["one GitLab issue<br/>per CVE"]
  end

  GATE{{"Human approves the pick,<br/>Orchestrator posts /remediate"}}

  subgraph REM["agentic-cve-remediation (on /remediate)"]
    direction LR
    R1["AI bumps the dependency"] --> R2["generate + run tests"] --> R3["merge request"]
  end

  QAPROD["gitops-cd-qa / -prod<br/>reviewer merges the MR"]
  ARGO["Argo CD"]
  ENV["dev → qa → prod"]

  PUSH --> CIP
  CADENCE --> ANA
  ANA --> GATE --> REM
  REM -->|merged| PUSH
  CIP -->|dev auto-merged| ARGO
  CIP -.->|published image| QAPROD
  QAPROD --> ARGO
  ARGO --> ENV
```

Underneath, these support every step:

| Provides                                              | Used by                                                   |
| ----------------------------------------------------- | --------------------------------------------------------- |
| Vault + External Secrets                              | GitLab, Quay, Artifactory, Keycloak, Orchestrator, Tekton |
| Keycloak / RHBK                                       | RHTPA, RHTAS (OIDC)                                       |
| ODF NooBaa                                            | Quay, RHTPA (S3 buckets)                                  |
| Red Hat Lightwell, `packages.redhat.com` _(external)_ | Artifactory proxies, RHTPA advisory data                  |
| OpenAI-compatible LLM endpoint _(external)_           | AI agent Tasks                                            |

Apart from the two rows marked _(external)_, everything above is installed by
the pattern. It needs no pre-provisioned git server, registry, identity provider
or object storage, only an OpenShift cluster.

## Repository layout

- **Validated Patterns install:** [`values-global.yaml`](values-global.yaml)
  selects the `prod` variant.
  [`variants/prod/values-prod.yaml`](variants/prod/values-prod.yaml) lists what
  Argo CD deploys. This variant sets up all three demo environments; it is not
  the demo app's `prod` environment.
- **Platform charts:** [`components/`](components/) contains the local Helm
  charts for services such as GitLab, Quay, and Vault.
- **Shared workflows:** [`pipelines/`](pipelines/README.md) defines the Tekton
  Tasks, Pipelines, triggers, and runtime configuration for both demos.
  [`images/`](images/README.md) and [`agent-skills/`](agent-skills/README.md)
  hold the worker image build files and the agent playbooks' authoring copies.
- **Demo workloads:** [`apps/`](apps/README.md) contains the Lightwell Java demo
  and the Spring Boot banking example.

[`bootstrap/`](bootstrap/README.md) is the RHDP Field Sourced Content (FSC)
entry point. [`cluster/`](cluster/README.md) contains optional helpers from the
manual demo; neither installation path requires them.

## Requirements

- An OpenShift cluster with `cluster-admin` access. Plan for at least 3 workers
  with 64 GiB RAM and 12 vCPUs each. RAM is the binding constraint: the
  concurrent pipeline runs during the install are what exhaust a worker.
- A default StorageClass.
- An API key for an OpenAI-compatible LLM endpoint, the one credential the
  pattern cannot generate for itself. You seed it after install, see below.

## Installing

### Validated Pattern

```sh
git clone https://github.com/project-lightpath/tssc-validated-pattern
cd tssc-validated-pattern
./pattern.sh make install
```

Or create a `Pattern` custom resource pointing at this repository in the
OpenShift console using the Validated Patterns Operator.

Set `AI_API_KEY` in the local checkout's gitignored `.env`, which also takes
`AI_BASE_URL` and `AI_MODEL` for an endpoint other than the default Red Hat
MaaS. From that checkout, you can run the following in a separate Bash terminal
while the install runs.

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

Seeding is a deliberate manual step: the key is the only credential the pattern
does not generate for itself, and it never goes in Git. Run it any time once the
Vault pod is up (during or after the install). The components that need the key
retry until it appears.

### Uninstalling the Validated Pattern

```sh
./pattern.sh make uninstall
```

Uninstalling is experimental. It removes the pattern's workloads but leaves the
operators installed, on purpose, so that reinstalling works.

To remove an operator too, delete its `Subscription` first, then its
`ClusterServiceVersion`:

```sh
oc -n <namespace> delete subscription <name>
oc -n <namespace> delete csv <name>
```

Reinstalling onto a cluster that already ran the pattern is not the same as a
fresh install: surviving PVCs and GitLab data may change what the install does.

### Field Sourced Content (legacy)

> FSC is the legacy RHDP entry point. It works and keeps working until the
> Validated Pattern is proven. Use the Validated Pattern for new installs.
> **Never install both paths on the same cluster:** they render Applications
> with the same names over the same components.

See the [RHDP order settings](bootstrap/README.md#install).

## Quick Start

### Verify the install

```sh
oc get applications -A
```

For the pattern's applications in `vp-gitops`, look for `Synced` (the live
resources match Git) and `Healthy` (the resources are ready).

### Rerun CVE analysis

To reset the demo, close existing issues for the same app and CVE before
starting a new run. The example uses Spring Boot. For Lightwell, change `APP` to
`lightwell-java-demo-app`, `RUN_PREFIX` to `cve-analysis-lightwell-`, and
`SCM_SECRET` to `scm-auth-lightwell-secret`.

```sh
CLUSTER_DOMAIN=cluster.example.com  # Replace with your cluster domain, without apps.
APP=spring-boot-example-application
RUN_PREFIX=cve-analysis-spring-boot-
SCM_SECRET=scm-auth-secret

WORKSPACE_TEMPLATE=$(mktemp).yaml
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
Orchestrator operator generates its own admin password, RHTPA uses the Keycloak
demo user, and the RHTAS Rekor search UI needs no sign-in at all.

```sh
# GitLab root user
oc get secret tssc-gitlab-root-password -n gitlab -o jsonpath='{.data.password}' | base64 -d; echo

# Automation Orchestrator admin user
oc get secret automationorchestrator-demo-initial-admin-password \
  -n automation-orchestrator-operator-system \
  -o jsonpath='{.data.password}' | base64 -d; echo

# Artifactory admin user (trim off 'admin@*=')
oc get secret artifactory-admin -n artifactory -o jsonpath='{.data.password}' | base64 -d; echo

# Quay superuser (user 'quayadmin')
oc get secret tssc-quay-admin -n quay-registry -o jsonpath='{.data.password}' | base64 -d; echo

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

# Quay
oc -n quay-registry get route quay-quay

# RHTPA
oc -n trusted-profile-analyzer get route

# RHTAS (Rekor, Fulcio, TUF and the Rekor search UI)
oc -n trusted-artifact-signer get route
```

To open the optional Vault UI, run
`oc -n vault port-forward svc/vault 8200:8200`, then visit
<http://localhost:8200> and sign in using the token method:

```sh
oc -n vault get secret vault-token -o jsonpath='{.data.token}' | base64 -d
```

## Support

Best-effort by the maintainers. This is a demonstration and enablement asset,
not a Red Hat product, and it carries no SLA. Report problems with the pattern
as [issues](https://github.com/project-lightpath/tssc-validated-pattern/issues);
bugs in the products it deploys belong to those products.
