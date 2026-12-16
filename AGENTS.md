# knowledgesystems-k8s-deployment

Public Kubernetes glue for the Knowledge Systems group: Argo Applications, Deployments, Services, Ingresses, Helm values. Cluster-level secrets and private per-deployment config live in `portal-configuration` (private repo).

## Layout

```
argocd/aws/<account>/clusters/<cluster>/
  apps/
    argocd/          # Argo Application files (app-of-apps target)
    <app-name>/      # Per-app manifests (Deployment, Service, Ingress, values.yaml, etc.)
```

Three AWS accounts in use:
- **203403084713** — cBioPortal Public
- **666628074417** — MSK
- **762447640649** / **175678591974** — OncoKB

## Conventions

### Comments

- **Current state only.** Comments describe what the code does *now*. Don't reference prior implementations, previous bugs, or what changed — `git log` / `git blame` carry that.
- **Bias toward fewer comments.** Add one when the *why* is non-obvious (a hidden constraint, a workaround for a specific bug, behavior that would surprise a reader). If removing the comment would not confuse a future reader, don't write it.
- **No "why I changed this" comments.** Bad: `# Switched from X to Y because the old approach …`. Good: `# Pinned static binary for reproducibility`.

### Argo Application style

- App-of-apps target: every Application file in `apps/argocd/` is picked up by the parent `argocd` Application.
- Prefer `automated: {prune: true, selfHeal: true}` for apps that should track git automatically. The `argocd` app-of-apps is intentionally manual-sync (gate adding/removing Applications).
- When something in-cluster mutates a Resource (e.g. a CronJob patches a ConfigMap), pair `ignoreDifferences` on the field with `syncOptions: [RespectIgnoreDifferences=true, ServerSideApply=true]` on the Application. ServerSideApply lets Argo build the patch from managed-fields and skip the ignored JSON pointer.

### Exposing an app (cbioportal-prod)

- New apps use Traefik, not an nginx-class `Ingress`; those are kept only for backwards compatibility. Template: `apps/fusion-annotation/ingressroute.yaml` — an `IngressRoute` on `websecure`, an `IngressRoute` on `web` with a permanent-redirect `Middleware`, and an explicit `Certificate` (`letsencrypt-prod`) whose Secret the `websecure` route serves.
- Traefik applies 300s forwarding timeouts globally, so nginx annotations for timeouts, body size and buffering have no equivalent per route. Don't add a `buffering` middleware to an app that streams (SSE, MCP).
- DNS is a CNAME to the ingress load balancer. Remove records for hosts that are no longer used: a stale A record can end up pointing at someone else's address.
- After a manual sync, check `kubectl get ingressroute,certificate,challenge -n <namespace>`, then `curl -sI http://<host>/` (expect a redirect to HTTPS) and the app's health or API path.

### Deployments

- Copy from a manifest on `master`, not from an open PR; they change during review.
- In `genome-nexus`, run on that node group: `nodeSelector: workload: genome-nexus`, the matching toleration and a preferred pod anti-affinity on `kubernetes.io/hostname`, so replicas spread and the PDB protects against losing a node (see `apps/fusion-annotation/fusion-annotation-api.yaml`). Avoid `x86-general` for steady workloads: it is a small burstable pool, and a rolling update's surge pod can make it scale up.
- Size the memory request from measured RSS (`docker stats` under load) with the limit above the peak, then revisit it with `kubectl top pod`.
- Apps that stream or hold long requests set `terminationGracePeriodSeconds` to the longest request plus a margin; the default is 30s.
- Public images that track `:latest` use the Keel annotations in `apps/fusion-annotation/fusion-annotation-api.yaml` (`policy: force`, `trigger: poll`, `match-tag: "true"`). Keel polls anonymously and pods have no pull secret, so the Docker Hub repository must be public and already hold the tag before the PR merges.

### Kustomize subdir pattern

For ConfigMaps whose data is prose-shaped (markdown, SQL, scripts), prefer real `.md`/`.sql`/`.sh` files plus a `kustomization.yaml` with `configMapGenerator` + `disableNameSuffixHash: true` — kept in `portal-configuration` so the source is editable as proper files. A dedicated Argo Application (e.g. `cbioagent-msk-configmaps`) points at the Kustomize subdir; the broader portal-configuration Application uses `directory.exclude` so it doesn't apply `kustomization.yaml` as a plain manifest.

### Secrets

Don't add Secret manifests to this repo. They live in `portal-configuration` under `secrets/<app>/`.
