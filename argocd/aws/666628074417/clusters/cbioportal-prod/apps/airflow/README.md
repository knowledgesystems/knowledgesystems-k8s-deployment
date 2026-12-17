# Prod Airflow

Helm chart 1.15.0 deployed by ArgoCD ([../argocd/airflow.yaml](../argocd/airflow.yaml)), using the image built from [Dockerfile](Dockerfile).

## Backups

Both go to `s3://cbioportal-airflow-backups-666628074417` (bucket in `iac/aws/666628074417/shared/s3`, IAM in `iac/aws/666628074417/clusters/cbioportal-prod/iam`).

| What | Where | How | Kept |
|---|---|---|---|
| Metadata DB: run history, users and roles, variables, pools, DB-stored connections | `db/airflow_metadata_<UTC timestamp>.dump` | `airflow-db-backup` CronJob ([backup-cronjob.yaml](backup-cronjob.yaml)), daily 02:00 UTC, `pg_dump --format=custom` | 90 days |
| Task logs | `logs/` | Airflow remote logging (`config.logging` in [values.yaml](values.yaml)). Logs are also kept on EFS. | 365 days |

The backup roles can't delete objects; only the bucket's lifecycle rules expire them.

The DB dump is not enough on its own. Connections and variables in it are encrypted with the `airflow-fernet-key` secret, so keep that secret (and `airflow-webserver-secret-key`) with the other Airflow secrets.

### Run a backup now

```bash
kubectl -n airflow create job --from=cronjob/airflow-db-backup airflow-db-backup-manual-$(date +%s)
```

### Restore a dump

Restore into an empty database of the same Postgres major version (16), using the same fernet key:

```bash
aws s3 cp s3://cbioportal-airflow-backups-666628074417/db/<file>.dump .
pg_restore --clean --if-exists --no-owner --dbname "<connection URL>" <file>.dump
```

### Copy existing EFS logs to S3 (one time, after enabling remote logging)

Logs written before remote logging was enabled are only on EFS (PVC `airflow-logs`). Copy them so the UI can read them from S3:

```bash
kubectl -n airflow run airflow-logs-copy --rm -i --restart=Never --image=amazon/aws-cli:2.17.0 \
  --overrides='{"spec":{"serviceAccountName":"airflow-backup","imagePullSecrets":[{"name":"dockerhub-creds"}],
    "nodeSelector":{"workload":"airflow"},
    "tolerations":[{"key":"workload","operator":"Equal","value":"airflow","effect":"NoSchedule"}],
    "volumes":[{"name":"logs","persistentVolumeClaim":{"claimName":"airflow-logs"}}],
    "containers":[{"name":"copy","image":"amazon/aws-cli:2.17.0",
      "command":["aws","s3","sync","/logs","s3://cbioportal-airflow-backups-666628074417/logs/","--no-progress"],
      "volumeMounts":[{"name":"logs","mountPath":"/logs","readOnly":true}]}]}}'
```
