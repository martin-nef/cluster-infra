# Restart Deployments on GHCR latest pushes

```text
GitHub registry webhook → github-event-listener → ghcr-images → image-rollout → Deployment
```

Use a regular or init container with an explicit `ghcr.io/owner/image:latest` and
`imagePullPolicy: Always`. Those are the only Deployment settings needed.
No registration, credentials or Git changes per push.
Pin to a version or digest to stop following the tag.

An image volume opts in with the same tag and `pullPolicy: Always`.
A matching push restarts the whole pod so the kubelet mounts the new files.

```yaml
volumes:
  - name: tool
    image:
      reference: ghcr.io/owner/tool:latest
      pullPolicy: Always
```

The controller records the most recent digest per Deployment. A repeat
after another tracked image changes can cause an extra restart. A Recreate
Deployment stops the old pod first and interrupts any active sessions.

For example, an app `web` in repo `martin-nef/web` pushes
`ghcr.io/martin-nef/web:latest` from its CI and has this in the Deployment
in its `deploy/`.

```yaml
spec:
  template:
    spec:
      containers:
        - name: web
          image: ghcr.io/martin-nef/web:latest
          imagePullPolicy: Always
```

For a Deployment named `web` in namespace `web`, check the next push with
`kubectl logs -n image-rollout deploy/image-rollout` and look for
`restarted "web/web"`.

The listener checks the signature and publishes the reference and digest.
The service long-polls the event bus HTTP API. For a latest event it lists
Deployments across namespaces, matches the exact reference, and records the
digest on the pod template. Kubernetes follows each Deployment's own rollout
strategy. Nodes pull the current tag. Duplicate digests are skipped, while
out-of-order events can cause an extra restart. Conflicts and API failures
are retried through the bus with exponential backoff and a limit on
delivery attempts. A missed event requires a new push or manual
rollout. Inspect the listener and image-rollout logs to trace a delivery.

## If a push does not restart the Deployment

GitHub associates the package with its source repository when a workflow
first publishes it using the repository’s `GITHUB_TOKEN`.
A matching package and repository name alone
does not establish the association.

For an existing unlinked package, open your GitHub profile, choose
**Packages**, open the package, select **Connect repository**, choose the
source repository and confirm. When publishing from the command line,
set the OCI label `org.opencontainers.image.source=https://github.com/OWNER/REPO`.
See [GitHub’s package linking guide](https://docs.github.com/en/packages/learn-github-packages/connecting-a-repository-to-a-package).

## Permissions and removal

Install the ghcr-images topic and token rule in event-bus before starting
this service. The subscriber can read Deployment specs, including inline
environment variables. It cannot read Secret objects. The ClusterRole
allows patching Deployments, so the admission guard must stay active.
It denies pod spec changes and restricts annotation edits to the digest.
Remove the ClusterRoleBinding before removing the admission guard.
See guard.yaml for the exact controls.

## Development

Run `go test -race ./...`, `go vet ./...`, `golangci-lint run ./...`
and `kubectl kustomize .`. Bump newTag in kustomization.yaml when changing
the binary or Containerfile. The image-rollout workflow builds both Linux
architectures on PRs and pushes the versioned image on main.
