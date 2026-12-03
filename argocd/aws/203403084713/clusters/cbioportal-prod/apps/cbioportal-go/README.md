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
| `AnalysisTemplate cbioportal-go-gate` | The gate: checks a Rollout's new pods before users move to them. See [The gate](#the-gate). |
| `CronJob cbioportal-go-mirror` | After each production switch (Reloader, on a change to `cbioportal-db-status`) and hourly: when production serves a new import (and none is running), clones it into the inactive color, builds the Go portal's tables, then flips the pointer; otherwise leaves the pointer as is. It waits while a Rollout has not moved its users to the pointer's databases. |
| `ServiceAccount/Role/RoleBinding cbioportal-go-mirror-job*` | Lets the CronJob `get`/`patch` only `cbioportal-go-active`, and read the two Rollouts, their Deployments and ReplicaSets. |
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
- **While a Rollout has not moved its users to the pointer's databases** it does
  nothing. This is the case while the gate checks new pods, and after the gate
  failed. See [The gate](#the-gate).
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
switch all their pods at once, after the gate passes
([Blue-green switches](#blue-green-switches));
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
builds are the ones both deployments read. The gate
(`cbioportal-go-gate.yaml`) runs the same release's checks
(`cbioportal/cbioportal-go-e2e:<X.Y.Z>`). To upgrade, set the new tag in all
four files in one pull request. Releases are listed at
<https://github.com/cBioPortal/cbioportal-go/releases>. If the new release
fails the gate, users stay on the old one: see [The gate](#the-gate).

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
3. When all new pods are ready, the gate checks them ([The gate](#the-gate)).
   Users stay on the old pods meanwhile.
4. When the gate passes, Rollouts points the Service at the new pods.
   Every request from then on answers from the new import.
   When it fails, users stay on the old pods and the new ones stop.
5. The old pods finish their requests and stop a minute later.

Without this, pods would be replaced one at a time, and for about a minute a
page could get answers from both imports. To see a switch:
`kubectl argo rollouts get rollout cbioportal-go` (with the
[kubectl plugin](https://argo-rollouts.readthedocs.io/en/stable/installation/#kubectl-plugin-installation)),
or `kubectl get rollout cbioportal-go cbioportal-go-api`.

## The gate

Users are never moved to a new import or a new release that fails our
tests. Before a Rollout moves users to its new pods, it runs a Job that
checks them: the gate (`cbioportal-go-gate.yaml`, an Argo Rollouts
`prePromotionAnalysis`). The Job runs on the `cbio-dev` nodes and reaches
the new pods through `<name>-preview` and the current ones through
`<name>`, inside the cluster.

**What it checks**, in order, stopping at the first failure. The cbioportal-go
repo's `docs/deployment.md` ("The gate") has the details.

| Check | Runs for | Takes | Fails when |
|---|---|---|---|
| go's contract tests that hold on any data | both Rollouts | under a minute | a test fails on the new pods |
| key API answers (study list, study view counts, clinical bins, mutations, molecular data, …) of the new and the current pods compared | both Rollouts | 1 to 2 minutes | a new pod's answer is worse: an error, an empty list, or a list with over 10% fewer items. Other differences are expected after a new import and are only listed. |
| the frontend's remote e2e suite (Playwright), at the frontend commit the new pods serve | `cbioportal-go` only | about 30 to 40 minutes (an estimate from frontend CI's test times; 60 at most) | a test fails on the new pods, again when its spec file runs once more, but passes on the current pods |

So `cbioportal-go-api` switches a few minutes after its new pods are ready,
and `cbioportal-go` about half an hour later. The Job stops after 110 minutes at most,
and then counts as failed.

**When the gate fails**, the Rollout stops (its status is `Degraded`, with
a message that starts with `RolloutAborted`). Users stay on the current
pods, and the new pods stop. The Job's log says why:

```bash
kubectl argo rollouts get rollout cbioportal-go   # lists the AnalysisRun and its Job
kubectl logs job/<that Job's name>                # the gate's log: which check failed, and why
```

While a Rollout has not moved its users to the databases the pointer
names, the mirror builds nothing. Otherwise it would rebuild the copy users
are on, because the pointer already calls that copy inactive. go then
stays on its current import until someone acts. What to do:

- **The failure was a passing problem** (a flaky test, an outside service
  that was down). Run the gate again:
  `kubectl argo rollouts retry rollout cbioportal-go`.
- **The failure is wrong, and the new pods are fine.** Let them through
  without the gate: `kubectl argo rollouts promote --full cbioportal-go`
  (if the Rollout stays aborted, run `retry` first and then
  `promote --full` while the gate runs).
- **The new import is bad.** Point `cbioportal-go-active` back at the
  color users are on, with the command in
  [Blue/green pointer](#bluegreen-pointer), and set `SOURCE_SNAPSHOT` back
  to that color's import too (its value before the switch, also in the
  mirror Job's log). That is the other color than the one the pointer
  names now: the mirror moved the pointer, and it does not move it again
  until users follow. The template then matches the current pods again,
  so the Rollout returns to `Healthy` at once, without a gate. The next mirror run switches to the same import again, or builds
  a newer one, and the gate checks it again. So act once the cause is
  fixed, or once production has a newer import.
- **The new release is bad.** Revert the release's pull request in this
  repository. If nothing else changed, the template then matches the
  current pods again and the Rollout returns to `Healthy` at once. If the
  mirror moved the pointer meanwhile, the gate checks the old release on
  the new import, and users move when it passes. Until the revert, the
  Rollout keeps the bad release as its target, so every new import would
  be checked with it and fail too. An `abort` alone does not change that.
- **To stop a gate that is running** (for example, to let a fix through
  sooner): `kubectl argo rollouts abort cbioportal-go`. Users stay on the
  current pods.

Use `cbioportal-go-api` in these commands for the API's Rollout. Each
Rollout has its own gate: when only one fails, www's browsers and its API
serve different imports until it is resolved. The Java reference follows
the pointer without a gate, so nightly parity can show data differences
while a gate failure is unresolved. While the mirror
waits, it leaves `SOURCE_SNAPSHOT` as it is, so the pods do not restart:
it then names the import the pointer names, not the one users are on.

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
