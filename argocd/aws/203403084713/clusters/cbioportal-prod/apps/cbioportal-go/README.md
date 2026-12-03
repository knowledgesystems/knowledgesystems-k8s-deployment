# cbioportal-go

> [!WARNING]
> **Experimental.** go.cbioportal.org runs
> [cbioportal-go](https://github.com/cBioPortal/cbioportal-go), an experiment to
> reimplement cBioPortal in Go. It is not an official cBioPortal release and
> not a supported service: results may differ from www.cbioportal.org, and it
> may change, break or be taken down at any time. Every page shows an
> "experimental preview" banner.

Go reimplementation of the cBioPortal backend (REST API + bundled React frontend),
served at https://go.cbioportal.org. Backed by ClickHouse Cloud; an hourly job mirrors
production's data (zero-copy clone of the live `cbioportal_public_<color>`) after each
production import. Studies
can also be loaded by hand with `deploy/publish-local-studies.sh` from the
cbioportal-go repo.

## Components (all in `default` namespace)

| Resource | Purpose |
|---|---|
| `Deployment cbioportal-go` | 2 replicas of `cbioportal/cbioportal-go:latest` on port 8080 (API + frontend from `/app/frontend`), stateless: sessions in the public session service, logins in the public session Redis. Keel rolls it on new `:latest` digests; Reloader rolls it when `cbioportal-go-active` or `clickhouse-go-portal` changes. |
| `Service cbioportal-go` | ClusterIP, port 80 → 8080. |
| `Rollout` / `Deployment` / `Service cbioportal-go-api`, `Service cbioportal-go-api-preview` | The public REST API: api.cbioportal.org and www's non-browser API traffic. API-only, stateless: sessions in the public session service. 2 replicas on the same databases. It runs a pinned release (`cbioportal/cbioportal-go:<X.Y.Z>`) on the on-demand `cbio-api` nodes. The Rollout runs the pods and switches them blue-green; the Deployment holds their template. See [Blue-green switches](#blue-green-switches). |
| `Deployment` / `Service cbioportal-go-master`, `cbioportal-go-beta` | master.cbioportal.org and beta.cbioportal.org: 1 pod each of `cbioportal/cbioportal-go:latest` (Keel rolls them on every push to go's main), on the same databases and session service as www, with no sign-in and crawlers kept out. master loads the frontend's master build from frontend.cbioportal.org; beta serves the frontend built into the image, so it shows the next go release as it will ship. Their routes are in `apps/cbioportal/cbio-ingress.yml`. See [master and beta](#master-and-beta). |
| `TraefikService cbioportal-www-mirror-{green,blue}` | Sends a mirrored quarter of www's browser API traffic to `cbioportal-go` as well as to Java, and discards go's answers. |
| `PodDisruptionBudget cbioportal-go`, `cbioportal-go-api` | Keep one pod serving through node drains. |
| `Ingress cbioportal-go-ingress` | Traefik + cert-manager TLS (`go-cbioportal-cert`) for go.cbioportal.org, with the `ipblock` and `ratelimit-host` middlewares. |
| `Deployment` / `Service cbioportal-java-reference`, `IngressRoute`, `Middleware java-reference-auth`, `Certificate java-cbio-cert` | Java cBioPortal on go's copy of production, at java.cbioportal.org behind a password: the reference nightly parity compares go with. See [The Java reference](#the-java-reference). |
| `ConfigMap cbioportal-go-active` | Blue/green pointer: `CBIOPORTAL_DB`, `CBIOPORTAL_RAW_DB`, `CBIOPORTAL_REF_DB`. |
| `CronJob cbioportal-go-mirror` | After each production switch (Reloader, on a change to `cbioportal-db-status`) and hourly: when production serves a new import (and none is running), clones it into the inactive color, builds the Go portal's tables, then flips the pointer; otherwise leaves the pointer as is. |
| `ServiceAccount/Role/RoleBinding cbioportal-go-mirror-job*` | Lets the CronJob `get`/`patch` only `cbioportal-go-active`. |
| `Application cbioportal-go` (`apps/argocd/`) | Auto-sync (prune + selfHeal) of this directory. |

`cbioportal-go-api` and `cbioportal-go` answer real users (and `cbioportal-go`
will serve www's browsers), so they run on the on-demand `workload=cbio-api`
nodes. `cbioportal-java-reference` runs on the `workload=cbio-dev` node pool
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

Reloader sees the ConfigMap change and moves `cbioportal-go`, `cbioportal-go-api` and
`cbioportal-java-reference` to the new databases. `cbioportal-go-api` switches all its
pods at once ([Blue-green switches](#blue-green-switches)); the others replace one pod at a
time, so the site stays up.

The ConfigMap in git is only the initial seed. The Argo Application lists the three keys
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
- **Image**: `cbioportal/cbioportal-go:latest` on Docker Hub (multi-arch amd64+arm64, uid
  10001) with the API as entrypoint and the frontend in `/app/frontend`.
- **Argo**: the `argocd` app-of-apps is manual-sync; sync it to create the
  `cbioportal-go` Application.

## The public API

`cbioportal-go-api` answers api.cbioportal.org
(`apps/cbioportal-api/cbioportal-api-ingress.yaml`) and www.cbioportal.org's
non-browser API traffic, from scripts and agents (the non-browser routes of
`apps/cbioportal/cbio-www-ingressroute.yml`). Its name has no color, so the
import pipeline's weekly color swap leaves these routes alone. go follows
production's imports through its own mirror of the database. To upgrade go,
set a newer release tag on `cbioportal-go-api`'s image.

## Blue-green switches

`cbioportal-go-api` switches to a new import or release in one step, like the
import pipeline's color swap:

1. The mirror moves the pointer, or a pull request sets a new release.
   Reloader or Argo CD updates the pod template in the Deployment.
2. Argo Rollouts starts a full new set of pods next to the old one.
   `cbioportal-go-api-preview` reaches them.
3. When all new pods are ready, Rollouts points `cbioportal-go-api` at them.
   Every request from then on answers from the new import.
4. The old pods finish their requests and stop a minute later.

Without this, pods would be replaced one at a time, and for about a minute a
page could get answers from both imports. To see a switch:
`kubectl argo rollouts get rollout cbioportal-go-api` (with the
[kubectl plugin](https://argo-rollouts.readthedocs.io/en/stable/installation/#kubectl-plugin-installation)),
or `kubectl get rollout cbioportal-go-api`.

## master and beta

master.cbioportal.org and beta.cbioportal.org run go's main branch, so changes can be tried before a release reaches www. Both read the mirror's databases, which the pinned release builds. A change on main that needs new tables shows up on master and beta only after that release reaches the mirror; until then, go falls back to working the values out when it reads them.

The weekly public color swap (knowledgesystems/cmo-pipelines, `public-db-color-swap-config.yaml`) also sets the service for these two hosts in `cbio-ingress.yml`. Its `host_to_service_map` must name `cbioportal-go-master` and `cbioportal-go-beta` for both colors; otherwise each swap moves the hosts back to the Java deployments.

## The Java reference

`cbioportal-java-reference` runs Java cBioPortal, the release go matches
(`/api/info` `portalVersion` on go), as one small pod. It is the reference
that nightly parity compares go with, and it stays after browsers on www move
to go and production Java is turned off.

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
