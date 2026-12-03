# cbioportal-go

[cbioportal-go](https://github.com/cBioPortal/cbioportal-go) is the Go
reimplementation of the cBioPortal backend (REST API + bundled React frontend).
It serves www.cbioportal.org: its browsers from `cbioportal-go`, its scripts and
agents (and api.cbioportal.org) from `cbioportal-go-api`. go.cbioportal.org
serves the same pods as www's browsers. Backed by ClickHouse Cloud; a job mirrors
production's data (zero-copy clone of the live `cbioportal_public_<color>`) after each
production import. Studies
can also be loaded by hand with `deploy/publish-local-studies.sh` from the
cbioportal-go repo.

## Components (all in `default` namespace)

| Resource | Purpose |
|---|---|
| `Rollout` / `Deployment` / `Service cbioportal-go`, `Service cbioportal-go-preview` | www.cbioportal.org's browsers and go.cbioportal.org: 2 replicas of a pinned release (`cbioportal/cbioportal-go:<X.Y.Z>`) on port 8080 (API + frontend), with www's settings. Stateless: sessions in the public session service, logins in the public session Redis. The Rollout runs the pods and switches them blue-green when `cbioportal-go-active` or `clickhouse-go-portal` changes; the Deployment holds their template. See [www.cbioportal.org's browsers](#wwwcbioportalorgs-browsers). |
| `Service cbioportal-go` | ClusterIP, port 80 → 8080. |
| `Rollout` / `Deployment` / `Service cbioportal-go-api`, `Service cbioportal-go-api-preview` | The public REST API: api.cbioportal.org and www's non-browser API traffic. API-only, stateless: sessions in the public session service. 2 replicas on the same databases. It runs a pinned release (`cbioportal/cbioportal-go:<X.Y.Z>`) on the on-demand `cbio-api` nodes. The Rollout runs the pods and switches them blue-green; the Deployment holds their template. See [Blue-green switches](#blue-green-switches). |
| `TraefikService cbioportal-www-mirror-{green,blue}` | No longer used by any route: they mirrored a quarter of www's browser API traffic from Java to `cbioportal-go`. To be deleted. |
| `PodDisruptionBudget cbioportal-go`, `cbioportal-go-api` | Keep one pod serving through node drains. |
| `Ingress cbioportal-go-ingress`, `Middleware go-noindex` | Traefik + cert-manager TLS (`go-cbioportal-cert`) for go.cbioportal.org, with the `ipblock` and `ratelimit-host` middlewares, and an `X-Robots-Tag: noindex` header so search engines index www only. |
| `Deployment` / `Service cbioportal-java-reference`, `IngressRoute`, `Middleware java-reference-auth`, `Certificate java-cbio-cert` | Java cBioPortal on go's copy of production, at java.cbioportal.org behind a password: the reference nightly parity compares go with. See [The Java reference](#the-java-reference). |
| `ConfigMap cbioportal-go-active` | Blue/green pointer: `CBIOPORTAL_DB`, `CBIOPORTAL_RAW_DB`, `CBIOPORTAL_REF_DB`, and `SOURCE_SNAPSHOT`, the production import go serves (see [Blue/green pointer](#bluegreen-pointer)). |
| `CronJob cbioportal-go-mirror` | After each production switch (Reloader, on a change to `cbioportal-db-status`) and hourly: when production serves a new import (and none is running), clones it into the inactive color, builds the Go portal's tables, then flips the pointer; otherwise leaves the pointer as is. |
| `ServiceAccount/Role/RoleBinding cbioportal-go-mirror-job*` | Lets the CronJob `get`/`patch` only `cbioportal-go-active`. |
| `Application cbioportal-go` (`apps/argocd/`) | Auto-sync (prune + selfHeal) of this directory. |

`cbioportal-go-api` and `cbioportal-go` serve www, so they run on the
on-demand `workload=cbio-api` nodes. `cbioportal-java-reference` runs on the `workload=cbio-dev` node pool
(arm64 spot), alongside the other dev/preview cBioPortal instances.

## Blue/green pointer

ClickHouse holds two sets of databases, `dev_cbioportal_public_go_{blue,green}` plus
their `_raw` and `_ref` companions. `cbioportal-go-active` names the set being served.

What the three databases of a color hold (the API reads all three: `-db`, `-raw-db`,
`-ref-db`):

| Database | Holds | Built by the mirror job as |
|---|---|---|
| `…_<color>_ref` | Reference data the API joins against: genes, gene aliases, cancer types, reference-genome positions. | A zero-copy `CLONE AS` of every production table (minus auth/credential tables). Production already has the reference tables, and the rest of the clone is the source for the other two databases. |
| `…_<color>_raw` | Per-gene data in the "staging" shape the API reads for a few endpoints (expression, CNA, methylation and generic-assay matrices, profiles, timeline). | Views over production's `genetic_alteration_derived` / `generic_assay_data_derived` and copies of a few small tables — no bulk copy. |
| `…_<color>` | The portal model the API mainly serves: studies, samples, patients, clinical data, mutations, CNA, structural variants, case lists, gene panels, and the study-view `*_derived` tables. | Views over the clone's `*_derived` tables plus tables copied from production's normalized tables (tens of millions of rows at most). |

The names come from cbioportal-go's file importer, where `_raw` holds the staged
study files and `_ref` the reference data loaded from the cBioPortal seed dump; the
mirror fills the same three roles from production instead.

The mirror CronJob runs right after each production switch, and also every hour at 7
minutes past. The public color swap sets `public_db.active_color` in the
`cbioportal-db-status` ConfigMap (portal-configuration) when it marks an import complete,
and Reloader then starts a Job from the CronJob's template.
- **When production serves a new import** (and no import is running), it rebuilds the
  inactive color from production's live database. When the build succeeds, it switches
  the pointer to that color. A failed build leaves the pointer on the previous color,
  and the next run tries again.
- **Otherwise** it does nothing.

go's databases therefore follow each production import within minutes (a rebuild takes
about 5), or within the hour if that Job did not run. To switch
by hand (e.g. after loading studies into the inactive color, see below):

```bash
kubectl -n default patch configmap cbioportal-go-active --type=merge -p \
  '{"data":{"CBIOPORTAL_DB":"dev_cbioportal_public_go_green","CBIOPORTAL_RAW_DB":"dev_cbioportal_public_go_green_raw","CBIOPORTAL_REF_DB":"dev_cbioportal_public_go_green_ref"}}'
```

The mirror also writes `SOURCE_SNAPSHOT`, which names the production import the served
databases hold, such as `green 2026-11-24 08:32:30`. Its first word is the production
color. Production's import pipeline (`verify-management-state.sh` in cmo-pipelines)
reads it before an import and stops when go does not serve the production color, which
means the mirror has not followed the last color swap yet, or failed. After switching by hand,
set `SOURCE_SNAPSHOT` to match, or let the next mirror run set it.

Reloader sees the ConfigMap change and moves `cbioportal-go`, `cbioportal-go-api` and
`cbioportal-java-reference` to the new databases. `cbioportal-go` and `cbioportal-go-api`
switch all their pods at once ([Blue-green switches](#blue-green-switches));
`cbioportal-java-reference` replaces its one pod.

The ConfigMap in git is only the initial seed. The Argo Application lists the four keys
under `ignoreDifferences` with `RespectIgnoreDifferences=true` + `ServerSideApply=true`,
so syncs and selfHeal keep the patched values; editing the seed in git has no effect on
a live cluster.

## Loading studies

From a machine with the studies staged in a local ClickHouse (see the cbioportal-go
README), with the import credentials in the environment:

```bash
deploy/publish-local-studies.sh dev_cbioportal_public_go_blue \
  seed-cbioportal_hg19_hg38_v2.14.5.sql.gz msk_impact_2017 acbc_mskcc_2015
```

## Out-of-repo prerequisites

- **Secrets** (`portal-configuration`, branch `go-cbioportal-org`, under
  `secrets/cbioportal-go/`): `clickhouse-go-portal` (read-only user for the API) and
  `clickhouse-go-import` (user of the mirror CronJob: reads the live production color, writes the
  `dev_cbioportal_public_go_*` databases), each with `CLICKHOUSE_URL`, `CLICKHOUSE_USER`, `CLICKHOUSE_PASSWORD`.
  Merge that branch so the `portal-configuration` Application syncs them.
- **ClickHouse** databases and users for the `dev_cbioportal_public_go_*` prefix.
- **DNS**: a `go.cbioportal.org` record pointing at the Traefik load balancer (same
  target as the other `*.cbioportal.org` hosts). cert-manager issues the certificate
  over HTTP-01 once the record resolves.
- **Secret `cbioportal-java-reference-auth`** (with the others above): key `users`
  holds an htpasswd line (`htpasswd -nbB parity '<password>'`) for java.cbioportal.org.
  Without it Traefik refuses every request there.
- **DNS**: a DNS-only `java.cbioportal.org` record pointing at the Traefik load
  balancer, like `go.cbioportal.org`.
- **Image**: `cbioportal/cbioportal-go:<X.Y.Z>` releases on Docker Hub (multi-arch
  amd64+arm64, uid 10001) with the API as entrypoint and the frontend in `/app/frontend`.
- **ConfigMaps** `single-cell-frontend-config` and `public-portal-llms-txt`
  (portal-configuration), the frontend config and llms.txt www's Java pool also mounts.
- **Argo**: the `argocd` app-of-apps is manual-sync; sync it to create the
  `cbioportal-go` Application.

## The public API

`cbioportal-go-api` answers api.cbioportal.org
(`apps/cbioportal-api/cbioportal-api-ingress.yaml`) and www.cbioportal.org's
non-browser API traffic, from scripts and agents (the non-browser routes of
`apps/cbioportal/cbio-www-ingressroute.yml`). Its name has no color, so the
import pipeline's weekly color swap leaves these routes alone. go follows
production's imports through its own mirror of the database. To upgrade go,
see [Releases](#releases).

## Releases

`cbioportal-go`, `cbioportal-go-api` and the mirror CronJob run the same
release (`cbioportal/cbioportal-go:<X.Y.Z>`), so the databases the mirror
builds are the ones both deployments read. To upgrade, set the new tag in all
three files in one pull request. Releases are listed at
<https://github.com/cBioPortal/cbioportal-go/releases>.

## www.cbioportal.org's browsers

The browser routes of `apps/cbioportal/cbio-www-ingressroute.yml` send
www.cbioportal.org's browsers to `cbioportal-go`. They keep their rate limits,
IP blocks and crawler blocks. The service name has no color, so the weekly
color swap leaves these routes alone.

`cbioportal-go` runs with www's settings: the portal properties shipped in the
image (generated from www's `/config_service`) plus the arguments www's Java
pool sets on top. These are indexing by search engines, Google Analytics, Tag
Manager and Datadog browser monitoring, no data access tokens, and www's
frontend config and llms.txt from the same ConfigMaps. Sign-in uses www's
Google client and Microsoft app, whose redirect addresses are www's, so it
works on www only.

- **Upgrading.** See [Releases](#releases).
- **Rolling back to Java.** Point the browser routes back at
  `cbioportal-backend-public-<color>`, with the color www's Java pool runs
  (the one with replicas in `apps/cbioportal/cbioportal_backend_public_*.yaml`).
  Until the color swap stops managing that pool, it keeps running and follows
  each import.

## Blue-green switches

`cbioportal-go` and `cbioportal-go-api` each switch to a new import or release in
one step, like the import pipeline's color swap:

1. The mirror moves the pointer, or a pull request sets a new release.
   Reloader or Argo CD updates the pod template in the Deployment.
2. Argo Rollouts starts a full new set of pods next to the old one.
   `<name>-preview` reaches them.
3. When all new pods are ready, Rollouts points the Service at them.
   Every request from then on answers from the new import.
4. The old pods finish their requests and stop a minute later.

Without this, pods would be replaced one at a time, and for about a minute a
page could get answers from both imports. To see a switch:
`kubectl argo rollouts get rollout cbioportal-go` (with the
[kubectl plugin](https://argo-rollouts.readthedocs.io/en/stable/installation/#kubectl-plugin-installation)),
or `kubectl get rollout cbioportal-go cbioportal-go-api`.

## The Java reference

`cbioportal-java-reference` runs Java cBioPortal, the release go matches
(`/api/info` `portalVersion` on go), as one small pod. It is the reference
that nightly parity compares go with, and it stays after production Java is
turned off.

- **Same data as go.** It reads the clone of production's tables in the `_ref`
  database that `cbioportal-go-active` names, so it and go always answer from
  the same import. Reloader restarts it when the mirror switches go to a new
  import. The weekly production color swap doesn't affect it.
- **Read only.** It has no login, session service or response cache, so it
  writes nothing and every answer comes from the database.
- **Not public.** java.cbioportal.org asks for the user and password in
  `cbioportal-java-reference-auth`. It is not linked anywhere.
- **Upgrading.** When go matches a newer Java release, set that release's
  `-web-shenandoah` image here.

## Metrics and logs

Both deployments serve Prometheus metrics on port 9090 (`METRICS_ADDR`, not
exposed by the Services), scraped by Datadog's OpenMetrics check through the
pod annotation (namespace `cbioportal_go`), and write a JSON access log line
per request (`ACCESS_LOG`). Their ClickHouse queries carry `log_comment`
(`go.cbioportal.org`, `cbioportal-go-api`) in `system.query_log`.
