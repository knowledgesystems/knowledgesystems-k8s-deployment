# cell-explorer

Production deployment of [cell-explorer-py](https://github.com/cBioPortal/cell-explorer-py)
on `cbioportal-prod`. Served at https://cell-explorer.cbioportal.org.

Two-replica FastAPI app (serves API + frontend) on a dedicated `workload=cell-explorer`
spot nodegroup (2 nodes), with its catalog in Postgres (`DATABASE_URL` in the Secret). Zarr datasets
are fetched directly over HTTPS from the public cbioportal imaging bucket — no datasource
signing is configured (all datasets are public).

This app is brought up **manually, one resource at a time** (see Rollout), and its ArgoCD
Application is **manual-sync** (no automated/selfHeal/prune).

## Configuration (lives in `portal-configuration`)

The Deployment loads **all** runtime config via `envFrom` — a ConfigMap and a Secret that
are **not** in this repo. Both live in the private `portal-configuration` repo under
`argocd/aws/203403084713/clusters/cbioportal-prod/` (`configmaps/` and `secrets/cell-explorer/`).
During the manual bring-up below, apply them by hand; ongoing, the `portal-configuration`
ArgoCD Application reconciles them:

- **ConfigMap `cell-explorer-config`** — `configmaps/cell-explorer-configmap.yaml`
  (non-secret env: `ENVIRONMENT`, Keycloak URL/realm/client, CORS, `ZARR_ACCESS_ORIGIN`,
  cookie max-ages).
- **Secret `cell-explorer-secrets`** — `secrets/cell-explorer/cell-explorer-secrets.yaml`:
  - `KEYCLOAK_CLIENT_SECRET` — from the Keycloak `cell-explorer` realm
  - `ANTHROPIC_API_KEY` — chat agent
  - `ADMIN_API_KEY` — admin API (generate: `python -c "import secrets; print(secrets.token_urlsafe(32))"`)
  - `CLI_STATE_SECRET` — CLI auth (generate the same way)
  - `DATABASE_URL` — catalog Postgres (`postgresql+asyncpg://…?ssl=require`)
  - optional Langfuse: `LANGFUSE_PUBLIC_KEY`, `LANGFUSE_SECRET_KEY`, `LANGFUSE_BASE_URL`

Both set `namespace: cell-explorer`, so until this app creates that namespace they
error-then-self-heal on the `portal-configuration` Application. The pod stays in
`CreateContainerConfigError` until both exist.

## Rollout (manual, one resource at a time)

Bring it up in this order with `terraform`/`kubectl`, validating each step before the next:

1. **Nodegroup** — `terraform apply` in `iac/.../cbioportal-prod/eks` to create the
   `cell-explorer` spot nodegroup; wait for 2 nodes `Ready`.
2. **Namespace** — `kubectl apply -f namespace.yaml`.
3. **Config + Secret** — apply the ConfigMap and Secret from `portal-configuration`
   (`configmaps/cell-explorer-configmap.yaml`, `secrets/cell-explorer/cell-explorer-secrets.yaml`).
4. **PVC** — not needed; `pvc.yaml` only keeps the retired SQLite volume.
5. **Deployment + Service** — `kubectl apply -f deployment.yaml`; watch the pod reach
   `Ready` (`/health`). It stays in `CreateContainerConfigError` until step 3 exists.
6. **Ingress** — `kubectl apply -f ingress.yaml`.
7. **ArgoCD** — once validated, sync the manual-sync `cell-explorer` Application to bring
   everything under GitOps. It will not auto-sync; sync by hand.

### DNS

Point `cell-explorer.cbioportal.org` at the cluster's Traefik ingress load balancer
(same ELB as other `*.cbioportal.org` apps). cert-manager issues the TLS cert
automatically once DNS resolves and the ACME challenge can reach Traefik. The Ingress
uses `ingressClassName`/annotation `traefik` (the cluster's active controller — nginx is
not deployed).

### Seed the dataset catalog

Using `ADMIN_API_KEY`, create datasources/datasets via the admin API
(`POST /api/admin/datasources`, `POST /api/admin/datasets`). Mark public datasets
`is_public: true` so they serve without datasource credentials.

## MCP server

`mcp-deployment.yaml` + `mcp-ingress.yaml` run the Cell Explorer MCP server
(`packages/mcp`, image `ghcr.io/cbioportal/cell-explorer-mcp`, built by cell-explorer-py's
`ci.yml` on `main`): anonymous, public datasets only.

- Public at `https://mcp.cbioportal.org/cell-explorer/mcp`, per-IP rate limit 2/s burst 20
  plus the shared `ipblock` list. Its own certificate for the shared host.
- In-cluster at `http://cell-explorer-mcp.cell-explorer.svc:8000/cell-explorer/mcp`.
- Reads the catalog from the `cell-explorer` Service, the data from the public CDN.
  Settings are plain `env` in the Deployment; nothing secret.
- Rollout: `kubectl apply -f mcp-deployment.yaml`, wait for `Ready`, then
  `kubectl apply -f mcp-ingress.yaml`, then sync the `cell-explorer` Application.

## Scope reports service

`scope-reports-*.yaml` run **scope-reports**
([cBioPortal/scope-reports-service](https://github.com/cBioPortal/scope-reports-service)).
It is a small Node service for the scope portal (https://scope.mskcc.org), and it shares this
namespace's nodes but is otherwise unrelated to cell-explorer.

For a signed-in portal user it:
1. Checks with Supabase, using the user's own token, that they may see a report.
2. Returns a 5-minute presigned S3 link to the report file.

The report files live in the private bucket `msk-scope-reports` in the scope account
(890742576217). S3 serves the bytes directly, so there is no size limit.

- Public at `https://scope-reports.cbioportal.org`. Unauthenticated requests get `401`; only
  `/healthz` is open.
- AWS access is IRSA. The ServiceAccount `scope-reports` maps to
  `arn:aws:iam::203403084713:role/userServiceRoleScopeReports`, defined in
  `iac/aws/203403084713/shared/iam/scope-reports.tf`. The bucket policy in
  `iac/aws/890742576217/shared/s3/reports.tf` allows that role to read.
- Settings are plain `env` in the Deployment (the Supabase URL and the publishable key the portal
  already ships). Nothing is secret.
- The image is `ghcr.io/cbioportal/scope-reports-service`, built from that repo's `main` and
  pinned here by digest.
- Rollout:
  1. `kubectl apply -f` the ServiceAccount, the Deployment, then the PDB; wait for `2/2` ready.
  2. Point the `scope-reports.cbioportal.org` DNS record at the Traefik load balancer (see DNS).
  3. Apply the Ingress.
  4. Sync the `cell-explorer` Application.

## Notes
- Image tag is pinned (not `latest`). To deploy a new version, bump it in **both**
  `deployment.yaml` and `image-prepull.yaml`.
- Spot nodegroup (2 nodes, single AZ): one replica runs on each node
  (`topologySpreadConstraints`), and the PodDisruptionBudget keeps one serving while a
  node drains. Instance types are diversified (`m7i`/`m6i`/`m5` large) so the ASG can
  find spot capacity. The `image-prepull` DaemonSet keeps the image cached on both nodes
  so a replacement pod skips the image pull.
- `RollingUpdate` (maxSurge 1, maxUnavailable 0): deploys and Reloader restarts bring up
  a new pod before stopping an old one, so neither takes the site down.
- Each pod runs `alembic upgrade head` on start; a no-op unless a release adds a migration.
- Keycloak realm session timeouts gate re-login; keep the cookie max-ages in the
  `cell-explorer-config` ConfigMap (in `portal-configuration`) `<=` the realm's
  `ssoSessionMaxLifespan`.
