# Example applications

Each directory under `apps/` is one example application, with two
subdirectories:

```
apps/<name>/
  application/    the source code (Java/Maven + Containerfile)
  gitops/         the deployment Helm chart (environments/dev|qa|prod)
```

The GitLab seeding Job (`components/gitlab`) copies `application/` and
`gitops/` from this repository into two separate in-cluster GitLab projects
per demo. These are initial contents, not a continuous sync. Argo CD tracks
the seeded GitOps project, where promotions update the environment values.

To add a new example application:

1. Create `apps/<new-name>/application/` with the source code.
2. Create `apps/<new-name>/gitops/` with the deployment chart.
3. Add two entries to `components/gitlab/values.yaml` under
   `gitlab.groups[0].repo`:

   ```yaml
   - name: <new-name>-application
     source: apps/<new-name>/application
     defaultBranch: main
     # ... labels, pac, accessToken as needed

   - name: <new-name>-gitops
     source: apps/<new-name>/gitops
     defaultBranch: main
     # ... rewriteImageRepository, accessToken as needed
   ```

4. For the **Validated Patterns install**, add an `apps` entry in
   [`components/app-environments/values.yaml`](../components/app-environments/values.yaml)
   with the GitOps project, chart path, and environment values files.

For [FSC](../bootstrap/README.md), environments come from
`components.appEnvironments` in [`bootstrap/values.yaml`](../bootstrap/values.yaml)
plus a new block in
[`bootstrap/templates/app-environments.yaml`](../bootstrap/templates/app-environments.yaml),
which hardcodes the existing two demos.
