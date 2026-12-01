# Demo Guide — TSSC Validated Pattern

The end-to-end walkthrough: an intentionally vulnerable Java app gets its
CVEs found, fixed by an AI agent, built, and promoted to production.

Written for the RHDP cluster `cluster-6crl8` (FSC install of the `rhdp-fsc`
branch). For any other cluster, replace the domain and kubeconfig path.

- Cluster API: `https://api.cluster-6crl8.dyn.redhatworkshops.io:6443`
- Apps domain: `apps.cluster-6crl8.dyn.redhatworkshops.io`
- Kubeconfig: `--kubeconfig ~/.kube/clusters/rhdp-6crl8` (shorthand `oc $K`)

## Setup (once, ~2 min)

```bash
K="--kubeconfig=$HOME/.kube/clusters/rhdp-6crl8"
D=apps.cluster-6crl8.dyn.redhatworkshops.io

# GitLab root password
oc $K -n gitlab get secret tssc-gitlab-root-password -o jsonpath='{.data.password}' | base64 -d; echo

# RHTPA console password (user: demo)
oc $K -n keycloak get secret tssc-rhtpa-ui-password -o jsonpath='{.data.password}' | base64 -d; echo
```

| UI | URL | Login |
|---|---|---|
| GitLab | `https://gitlab-gitlab.$D` | `root` + first password |
| RHTPA | `https://server-trusted-profile-analyzer.$D` | `demo` + second password (Keycloak) |
| Quay | `https://quay-$D` | watch tags appear (no login needed to watch) |

State at install time: both `agentic-cve-analysis` runs completed and
`demo-smoke` succeeded — **GitLab already has one issue per CVE** on
`development/lightwell-java-demo-app`, and all six dev/qa/prod environments
are green.

## The demo

### 1. Show the sick patient

- **RHTPA console** → the `lightwell-java-demo-app` component: SBOM
  ingested, CVEs listed against the pinned dependencies.
- **GitLab** → project `development/lightwell-java-demo-app` → **Issues**:
  one issue per CVE. Each issue body carries an invisible HTML-comment
  block the analysis wrote:

  ```
  <!-- cve-decision
  SELECTED: "1"
  CVE_ID: CVE-2022-40152
  PACKAGE: com.fasterxml.woodstox:woodstox-core
  CURRENT_VERSION: 6.0.3
  FIXED_VERSION: 6.0.3.rhlw-00001
  JUSTIFICATION: ...
  -->
  ```

  `FIXED_VERSION` is the Lightwell backport: same version line, security
  fix rebuilt by Red Hat Lightwell.

### 2. Trigger the AI fix

Open one issue — Woodstox (CVE-2022-40152) is a nice single-line one —
and comment exactly:

```
/remediate
```

The issue-comment EventListener (PaC cannot match issue comments) starts
`agentic-cve-remediation`. Any decision field can be overridden in the
comment, e.g. `/remediate {"FIXED_VERSION": "6.0.3.rhlw-00002"}`.

### 3. Watch the agent work

```bash
oc $K -n tssc-app-ci get pipelinerun -w
```

The aider agent pod clones the repo, reads the `maven-remediation`
SKILL.md playbook, edits `pom.xml`, pushes a branch, and opens an MR in
GitLab referencing the issue.

### 4. Review the MR

In GitLab: the MR diff is the dependency bump to the `.rhlw-NNNNN`
version — the Lightwell pitch in one diff. **Merge it.**

### 5. CI fires automatically

Merge = push to `main` → PaC matches `.tekton/push-ci.yaml` →
`ci-build-publish`:

1. Maven build resolving the patched artifact through Artifactory
   (which mirrors the Lightwell repos)
2. Image pushed to Quay as `:<sha>`
3. Fresh SBOM uploaded to RHTPA
4. Finally-task starts `gitops-cd-dev`: auto-merged promotion MR in the
   gitops repo → Argo redeploys `lightwell-java-demo-dev`

### 6. Promote to qa / prod

Operator-invoked (same pattern as dev, per environment):

```bash
tkn -n tssc-app-ci pipeline start gitops-cd-qa  --use-param-defaults \
  -p component-name=lightwell-java-demo-app
tkn -n tssc-app-ci pipeline start gitops-cd-prod --use-param-defaults \
  -p component-name=lightwell-java-demo-app
```

Each opens (and auto-merges) the promotion MR in
`development/lightwell-java-demo-app-gitops`.

### 7. Show the cure

- **RHTPA**: the new SBOM for the `:<sha>` image shows that CVE gone —
  before/after on one screen.
- **Quay**: tag history for `tssc/lightwell-java-demo-app`.
- The dev/qa/prod Deployments run the patched image.

## Supporting commands

```bash
# live pipeline activity
oc $K -n tssc-app-ci get pipelinerun -w

# the remediation agent's actual output (aider editing pom.xml)
tkn -n tssc-app-ci pr logs -f <pipelinerun-name>

# check install/app health
oc $K get application -A
```

## Reset for the next audience

Old issues must be **closed first** — new ones are not created for the
same app/CVE. Close them in the GitLab UI, then:

```bash
cat > /tmp/ws.yaml <<'EOF'
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 5Gi
EOF

tkn -n tssc-app-ci pipeline start agentic-cve-analysis --use-param-defaults \
  --prefix-name cve-analysis-lightwell- --pipeline-timeout 3h \
  -p component-name=lightwell-java-demo-app \
  -p git-url=https://gitlab-gitlab.$D/development/lightwell-java-demo-app.git \
  -p revision=main \
  -p output-image=quay.$D/tssc/lightwell-java-demo-app:analysis \
  -p git-host=gitlab-gitlab.$D -p scm-provider=gitlab \
  -p scm-secret-name=scm-auth-lightwell-secret \
  -w name=workspace,volumeClaimTemplateFile=/tmp/ws.yaml \
  -w name=maven-settings,secret=maven-settings \
  -w name=git-auth,secret=scm-auth-lightwell-secret
```

(The spring-boot example app is reset the same way with
`component-name=spring-boot-example-application`,
`scm-secret-name=scm-auth-secret`.)

## Optional extras

- **AI-generated tests** (tech preview): comment `/generate-tests-unit`
  (or `-functional` / `-integration`) on any open MR — PaC generates
  regression tests for the change and posts them as another MR.
- **Vault UI** (no Route by design):
  `oc -n vault port-forward svc/vault 8200:8200`, then log in with the
  token from `oc -n vault get secret vault-token -o jsonpath='{.data.token}' | base64 -d`.

## Timing expectations

| Step | Typical |
|---|---|
| `/remediate` → MR opened | minutes (one dependency line) |
| CI build (Maven + image) | 10–20 min |
| dev promotion + Argo deploy | a few min after CI |
| Full CVE analysis (reset) | up to 3h timeout, usually much less |

## If something does nothing

- `/remediate` comment has no effect → check the EventListener and its
  Route, and the Note-hook webhook on the GitLab project:
  `oc -n tssc-app-ci get el,route`
- Everything AI-related 401s → the LiteMaaS key (30-day expiry from the
  order date); check `oc -n tssc-app-ci get secret ai-agent-secret`
- Wave-16 environments Degraded after a reset → expected until the next
  promotion lands; not an error
