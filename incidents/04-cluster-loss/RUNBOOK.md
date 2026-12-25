# Incident 4: the whole Kubernetes cluster is lost

## Symptom
Nodes, pods and persistent volumes are gone. `kubectl` cannot reach the cluster.
Only what lives outside the cluster survives: this git repo and the object store.

## What must live outside the cluster
- The backup bucket (here SeaweedFS in Docker, outside kind).
- Its credentials (`secrets/s3.env`, kept out of git on purpose, store them in a vault).
- The infrastructure code in git (kind config, Helm versions, manifests).

## Recover
```bash
./incidents/04-cluster-loss/rebuild.sh
```
It does, in order: create the cluster, install cert-manager, the CloudNativePG
operator and the Barman Cloud plugin (versions pinned), create the S3 secret and
`ObjectStore`, apply `deploy/postgres/cluster-recovery.yaml` (recovery from the
bucket), redeploy the app, then take a fresh base backup.

## Key points
- The recovered cluster archives under a NEW `serverName` (`orders-db-r2`). The old
  archive is only read, never written, so it stays a clean recovery source.
- The recovery follows the timeline history, so replay crosses earlier failovers.
- Recovery replays WAL since the newest base backup. More WAL means a longer replay.

## Verify
- `kubectl get cluster -n app` shows 3 healthy instances.
- Row count against the last known value (some recent rows can be lost, see below).
- Pods of the app are Ready and a new write works.
- A new base backup exists under the new `serverName`.

## After recovery (do not skip)
1. Take a base backup and re-apply the `ScheduledBackup`.
2. Reinstall monitoring and alerts (not part of `rebuild.sh` yet).

## Data loss (RPO)
Writes that were not yet archived are lost. WAL is archived when a segment fills
or after `archive_timeout` (5 minutes by default), so expect up to about that much.
Replicas do not protect against losing the whole cluster.

## Reproduce
`./incidents/04-cluster-loss/disaster.sh` then `./incidents/04-cluster-loss/rebuild.sh`.
