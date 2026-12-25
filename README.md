# pg-restore-drill

**A PostgreSQL disaster-recovery lab on Kubernetes.** A highly available database, continuous backups, monitoring and alerts, and five production-style incidents that are broken on purpose, recovered, and measured.

![ci](https://github.com/sonujha78/pg-restore-drill/actions/workflows/ci.yml/badge.svg)
![license](https://img.shields.io/badge/license-MIT-blue.svg)

> Everything runs on one Ubuntu machine (kind + Docker). The numbers show how the procedures behave, not production capacity. See [Limits](#limits-and-honest-notes).

---

## Why this project exists

Most teams have a backup job. Far fewer have ever restored from it. The gaps show up during the incident: backups stopped days ago, credentials changed, nobody knows the steps, or the restore takes hours longer than expected. A replica does not help with a bad `DELETE`, because the replicas copy it within milliseconds.

This project answers one question with evidence instead of opinions:

> **If the database is damaged right now, how fast can we get it back, and how much data do we lose?**

## What it does

- Runs a 3-instance PostgreSQL cluster (1 primary, 2 replicas) with CloudNativePG on a 4-node kind cluster.
- Sends base backups and WAL files to an S3-compatible object store that lives **outside** the cluster.
- Watches the database with Prometheus, Alertmanager and Grafana, with alert rules for the failures that matter.
- Reproduces five incidents with scripts, each with a runbook and measured results.
- Proves that backups can really be restored with an automatic verification script.

## Architecture

```mermaid
flowchart LR
  subgraph HOST["Ubuntu machine"]
    K6["k6 load test"]
    subgraph KIND["kind cluster, 4 nodes"]
      API["orders-api, FastAPI, 2 pods"]
      subgraph PG["CloudNativePG cluster orders-db"]
        P["primary"]
        R1["replica 1"]
        R2["replica 2"]
      end
      OP["CloudNativePG operator"]
      PLUG["Barman Cloud plugin"]
      MON["Prometheus, Alertmanager, Grafana"]
    end
    S3["SeaweedFS, S3 API, Docker container outside the cluster"]
  end
  K6 -->|"20 orders per second"| API
  API -->|"writes"| P
  P -->|"streaming replication"| R1
  P -->|"streaming replication"| R2
  P -->|"base backups and WAL"| PLUG
  PLUG -->|"upload"| S3
  OP -->|"manages and fails over"| PG
  MON -->|"scrapes metrics"| PG
```

The object store is deliberately not part of the cluster. If the cluster is lost, the backups must survive.

### How data reaches the backup

```mermaid
sequenceDiagram
  participant App as orders-api
  participant PG as Postgres primary
  participant Plug as Barman Cloud plugin
  participant S3 as Bucket pg-backups
  App->>PG: INSERT order
  PG->>PG: record the change in WAL
  PG->>Plug: archive a finished WAL segment
  Plug->>S3: upload WAL file
  Note over PG,S3: A base backup is also taken every day
  Note over PG,S3: Recovery = latest base backup + WAL replay up to a chosen moment
```

### Which recovery for which failure

```mermaid
flowchart TD
  A["Something went wrong"] --> B{"What was lost?"}
  B -->|"a pod or a node"| C["Automatic failover by CloudNativePG"]
  B -->|"data was deleted or changed"| D["Point-in-time recovery into a NEW cluster"]
  D --> E["Verify the rows, copy only the lost data back into production"]
  B -->|"the whole cluster"| F["rebuild.sh: recreate the cluster and recover from the bucket"]
  F --> G["Take a fresh base backup of the rebuilt cluster"]
  B -->|"backups exist but may be useless"| H["verify-restore.sh restores into a throwaway cluster"]
  H --> I{"PASS or FAIL"}
```

## Stack

| Layer | Tool and version |
| --- | --- |
| Kubernetes | kind v0.30.0, 1 control plane and 3 workers, Kubernetes v1.34 |
| Database | PostgreSQL 17 managed by CloudNativePG operator 1.31.0 (Helm chart 0.30.0) |
| Backup and WAL archive | Barman Cloud plugin v0.16.0 (chart 0.9.0), cert-manager v1.22.0 |
| Object storage | SeaweedFS 4.59 (S3 API), Docker container outside the cluster |
| Application | Python FastAPI 0.168.4, uvicorn 0.58.0, psycopg 3.3.11 |
| Monitoring | kube-prometheus-stack chart 96.9.5 (Prometheus, Alertmanager, Grafana, kube-state-metrics) |
| Load testing | k6 (run through Docker) |
| CI | GitHub Actions: kubeconform v0.6.7 for manifests, Trivy for the image |

## Repository layout

```text
app/                         orders-api (FastAPI) and its Dockerfile
deploy/kind/                 kind cluster config
deploy/postgres/             cluster, object store, backups, recovery cluster
deploy/objectstore/          script that starts SeaweedFS outside the cluster
deploy/monitoring/           Prometheus stack values, PodMonitor, alert rules
deploy/app/                  Kubernetes manifests for orders-api
incidents/01..05/            one folder per incident: scripts and RUNBOOK.md
scripts/k6/load.js           load test
scripts/verify-restore.sh    automatic restore verification
docs/results.md              measured results of every incident
.github/workflows/ci.yml     CI pipeline
```

## The five incidents

Each incident has a `RUNBOOK.md` (symptom, detect, diagnose, fix, verify) and numbers in [`docs/results.md`](docs/results.md).

### 1. The primary pod dies under load
`incidents/01-primary-failover/run.sh` force-deletes the primary while k6 writes 20 orders per second.
CloudNativePG promoted a replica on its own. Writes failed for about 25 seconds, 20.75% of k6 requests failed during the run, and no confirmed write was lost.

### 2. WAL archiving fails silently
The object store is stopped. The application keeps working, so users notice nothing, but WAL piles up and point-in-time recovery stops moving forward.
The `WalArchivingFailing` alert fired after 6 min 38 s. After the store came back, Postgres caught up on its own and the alert resolved. The WAL chain in the bucket had no gap.

### 3. `DELETE FROM orders;` without a WHERE clause
2601 rows became 2, and both replicas showed the same. High availability did not help.
Point-in-time recovery into a **new** cluster, stopped 6 seconds before the delete, returned exactly 2601 rows (cluster ready in 49 s on this tiny dataset). Only the lost rows were copied back, so the 2 orders written after the delete were kept.

### 4. The whole Kubernetes cluster is lost
Only the git repo and the object store survive. `incidents/04-cluster-loss/rebuild.sh` recreated the cluster, the operator and the plugin, recovered the database from the bucket and redeployed the app in **492 seconds**.
It recovered 2604 of 2609 rows. The 5 newest orders were not yet archived and were lost. RPO is not zero.

### 5. A backup exists but cannot be restored
`scripts/verify-restore.sh` builds a throwaway cluster from the archive, checks the data and prints PASS or FAIL. It passed in 49 s.
After the base backups were moved away from the bucket path, the Kubernetes `Backup` objects still said `completed` and the backup alerts stayed quiet, but the script returned FAIL (exit code 1). Moving the files back gave PASS again.

## Results at a glance

| Measure | Target | Measured |
| --- | --- | --- |
| Failover after primary pod loss | 60 s or less | about 25 s of failed writes |
| Confirmed writes lost in failover | none | 0 |
| Alert after WAL archiving breaks | 10 min or less | 6 min 38 s |
| Point-in-time restore into a new cluster | 15 min or less | 49 s (tiny dataset) |
| Full rebuild after losing the cluster | 15 min or less | 492 s |
| Data lost when the whole cluster is lost | 5 min of writes | 5 newest rows |
| Restore verification | automatic, pass or fail | PASS 49 s, FAIL when backups are missing |

Baseline without any incident: 1201 requests at 20 requests per second, 0% failed, p95 latency 9.66 ms.

## Alerts

| Alert | Fires when |
| --- | --- |
| `WalArchivingFailing` | the last archive failure is newer than the last success, for 5 minutes |
| `BackupFailed` | a failed backup is newer than the last completed one |
| `BackupTooOld` | no completed backup for more than 25 hours |
| `PostgresInstanceDown` | an instance reports down for 2 minutes |
| `ReplicationLagHigh` | a replica is more than 30 seconds behind for 5 minutes |

## Run it yourself

Needs Docker, kind, kubectl, Helm and `openssl`. It was built on Ubuntu with 12 cores and 14 GiB RAM.

```bash
git clone https://github.com/sonujha78/pg-restore-drill.git && cd pg-restore-drill
```

**1. Credentials for the object store (never committed, `secrets/` is in `.gitignore`)**

```bash
mkdir -p secrets
ACCESS_KEY=pgdr-backup
SECRET_KEY=$(openssl rand -hex 16)
printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n' "$ACCESS_KEY" "$SECRET_KEY" > secrets/s3.env
cat > secrets/s3.json << JSON
{"identities":[{"name":"backup","credentials":[{"accessKey":"$ACCESS_KEY","secretKey":"$SECRET_KEY"}],"actions":["Admin","Read","Write","List","Tagging"]}]}
JSON
```

**2. Cluster, object store and bucket**

```bash
kind create cluster --config deploy/kind/kind-config.yaml
./deploy/objectstore/start.sh
sleep 10
docker run --rm --network kind --env-file secrets/s3.env -e AWS_DEFAULT_REGION=us-east-1 \
  amazon/aws-cli --endpoint-url http://seaweedfs:8333 s3 mb s3://pg-backups
```

**3. Operators and the backup plugin**

```bash
helm repo add jetstack https://charts.jetstack.io
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm install cert-manager jetstack/cert-manager --version v1.22.0 -n cert-manager --create-namespace --set crds.enabled=true --wait
helm install cnpg cnpg/cloudnative-pg --version 0.30.0 -n cnpg-system --create-namespace --wait
helm install plugin-barman-cloud cnpg/plugin-barman-cloud --version 0.9.0 -n cnpg-system --wait
```

**4. Database with backups**

```bash
kubectl create namespace app
set -a; . secrets/s3.env; set +a
kubectl create secret generic s3-creds -n app \
  --from-literal=ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" --from-literal=ACCESS_SECRET_KEY="$AWS_SECRET_ACCESS_KEY"
kubectl apply -f deploy/postgres/objectstore.yaml
kubectl apply -f deploy/postgres/cluster.yaml
kubectl wait --for=condition=Ready cluster/orders-db -n app --timeout=300s
kubectl apply -f deploy/postgres/backup-first.yaml
kubectl apply -f deploy/postgres/scheduled-backup.yaml
```

**5. Application**

```bash
docker build -t orders-api:0.1.1 app/
kind load docker-image orders-api:0.1.1 --name pgdr
kubectl apply -f deploy/app/orders-api.yaml
kubectl port-forward -n app svc/orders-api 8080:80 &
curl -s localhost:8080/readyz
```

**6. Monitoring**

```bash
helm install monitoring prometheus-community/kube-prometheus-stack --version 96.9.5 \
  -n monitoring --create-namespace -f deploy/monitoring/kps-values.yaml --wait --timeout 10m
kubectl apply -f deploy/monitoring/cnpg-podmonitor.yaml -f deploy/monitoring/cnpg-alerts.yaml
```

**7. Baseline and incidents**

```bash
docker run --rm --network host -v "$PWD/scripts/k6":/scripts grafana/k6 run /scripts/load.js
./incidents/01-primary-failover/run.sh
# incident 2: see incidents/02-wal-archive-failure/RUNBOOK.md
./incidents/03-accidental-delete/break.sh && ./incidents/03-accidental-delete/restore.sh
./incidents/04-cluster-loss/disaster.sh && ./incidents/04-cluster-loss/rebuild.sh
./scripts/verify-restore.sh
```

Incident 3 ends with copying the lost rows back into production, and incident 4 ends with a fresh base backup. Both steps are written out in their runbooks.

## What I learned

- **High availability is not a backup.** Replicas copied the bad `DELETE` immediately. Only backup plus WAL brought the data back.
- **RPO is not zero.** Archive-based recovery loses whatever was not archived yet. Losing the whole cluster cost the 5 newest orders.
- **A completed backup job is not a working restore.** With the plugin, the cluster status did not fill the usual "last successful backup" fields, so the standard backup metrics stayed at 0. I read the `Backup` objects through kube-state-metrics instead. Even then, the objects stay `completed` if the files disappear. Only a real restore proves it.
- **Silent failures need alerts.** Broken WAL archiving has no user-visible symptom at all.
- **Rebuilding is not finished until the new cluster has its own backup.** The rebuilt cluster archives to a new `serverName` and has no base backup until one is taken.
- **CI found a real problem.** Trivy flagged known vulnerabilities in the old Starlette version, so the dependencies were upgraded and the app was tested again.

## Limits and honest notes

- It is a single-machine lab: no real availability zones, no network latency, small data. Restore times of seconds are for a tiny database and say nothing about large ones.
- SeaweedFS stands in for S3. The behaviour of a real cloud bucket (lifecycle rules, eventual errors) is not tested.
- The daily 02:00 UTC backup did not run overnight. The laptop was probably asleep, but I did not prove it. A temporary 2-minute schedule later confirmed that scheduled backups do fire.
- `rebuild.sh` does not reinstall monitoring. It is done by hand after a rebuild.
- Restore verification is a script you run. In production it should run on a schedule and alert on failure.
- Grafana uses a default password and credentials live in a local `secrets/` folder. Fine for a lab, not for production.

## License

MIT. See [LICENSE](LICENSE).
