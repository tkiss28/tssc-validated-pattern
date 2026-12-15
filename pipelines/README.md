# The Tekton layer

[`components/pipelines/`](../components/pipelines/README.md) is the Helm chart
that installs and configures OpenShift Pipelines. This top-level `pipelines/`
directory defines what Tekton runs: shared Tasks, Pipelines, triggers, and AI
configuration for both demos. Argo CD syncs these resources as plain YAML,
without Helm templating.

## Directory structure

```
pipelines/
  tasks/       Tekton Task definitions — the building blocks
               (git-clone, maven, buildah, AI agents, RHTPA upload,
               tssc-bump-maven, ...)
  pipelines/   Tekton Pipeline definitions — the workflows that compose
               the tasks (ci-build-publish, agentic-cve-analysis, ...)
  triggers/    The issue-comment EventListener — /remediate, /remediate-bump,
               and /generate-tests-* slash commands on GitLab issues
  config/      AI backend configuration (ai-agent-config) and agent-skill
               ConfigMaps — mounted into task pods at runtime
  tests/       Integration tests; not an Argo CD source
```

## How it's wired in

For the **Validated Patterns install**,
[`variants/prod/values-prod.yaml`](../variants/prod/values-prod.yaml) defines
four Argo CD Applications that sync these paths into `tssc-app-ci`:

| Application | Wave | Source path | What it applies |
|---|---|---|---|
| `tekton-tasks` | 4 | `pipelines/tasks` | Task definitions |
| `tekton-config` | 4 | `pipelines/config` | `ai-agent-config` + agent-skill ConfigMaps |
| `tekton-pipelines` | 5 | `pipelines/pipelines` | Pipeline definitions |
| `tekton-triggers` | 5 | `pipelines/triggers` | The issue-comment EventListener |

The variant uses `kustomize: true` to tell the clustergroup chart not to
emit Helm settings for these sources. There are no Kustomize overlays here;
Argo CD reads the YAML directories directly.

For **FSC**, the
[`bootstrap/` chart](../bootstrap/README.md#the-tekton-layer-and-pipelines-as-code)
creates its own Applications from the same source directories.

At runtime, a PipelineRun (started by PaC, the EventListener, `tkn`, or
another pipeline's `finally` task) resolves its Pipeline's `taskRef`
entries against the Task CRDs these Applications installed, and the AI
tasks read their configuration from the ConfigMaps via `envFrom` and
volume mounts.

## The trigger fabric: PaC + EventListener

CI events reach the Pipelines through TWO mechanisms, split by what each
one can match:

| Event | Consumer | Wiring |
|---|---|---|
| Push to default branch | Pipelines as Code | `.tekton/push-ci.yaml` committed in the app repo + Repository CR |
| Merge request (opened) | — nothing runs | Merge-gating is off; remediation MRs merge without a verify pipeline |
| MR comment (`/generate-tests-unit`) | Pipelines as Code | `.tekton/generate-tests-comment.yaml` committed in the app repo |
| **Issue comment** (`/remediate`, `/remediate-bump`, `/generate-tests-*`) | **agentic-issue-commands EventListener** | `pipelines/triggers/` + Note Hook webhook |

The split exists because PaC only understands push, MR and MR-comment
webhooks — it never matches a comment on an *issue*, and the issue-comment
slash commands are the demo's interactive entry point for remediation and
test generation. The GitLab seeding job
(`components/gitlab/templates/cm-gitlab-init.yaml`) registers both webhooks
on each application repository: the PaC webhook against the PaC controller
Route, and a Note Hook against the EventListener's Route, each with its
own shared-secret token (`gitlab-pac-webhook` / `gitlab-webhook-secret`).
The EventListener's CEL filters select issue comments that start with a
supported command.

### Remediation commands

Each command has its own trigger and Pipeline. Both read the CVE decision
from the issue. Put optional YAML or JSON decision overrides after the command.

| Issue comment | Pipeline | Remediation Task |
|---|---|---|
| `/remediate` | `agentic-cve-remediation` | `ai-remediate-dependency` |
| `/remediate-bump` | `cve-remediation-bump` | `tssc-bump-maven` |

Use `/remediate-bump` when the version is declared in the Maven project. The
Pipeline builds the updated project with `mvn package` and opens a PR or MR
when the build succeeds and there are POM changes to submit.

For detailed documentation of each pipeline, see the individual YAML
files — each has a comment header explaining what it does and how it's
triggered.
