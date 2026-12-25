# Incident 2: WAL archiving fails silently

## Symptom
Nothing visible to users. Writes keep succeeding. Backups look fine at a glance,
but new WAL files are not reaching object storage, so point-in-time recovery
stops at the last archived file. WAL piles up on the Postgres volume.

## Detect
- Alert `WalArchivingFailing` (last archive failure newer than last success, for 5 minutes).
- `pg_stat_archiver`: `failed_count` rising, `last_failed_time` newer than `last_archived_time`.

## Diagnose
```bash
PRIMARY=$(kubectl get cluster orders-db -n app -o jsonpath='{.status.currentPrimary}')
kubectl exec -n app $PRIMARY -c postgres -- psql -U postgres -c \
  "SELECT archived_count, failed_count, last_failed_time FROM pg_stat_archiver;"
kubectl exec -n app $PRIMARY -c postgres -- sh -c \
  'ls /var/lib/postgresql/data/pgdata/pg_wal/archive_status | grep -c ready'
kubectl logs -n app $PRIMARY -c plugin-barman-cloud --tail=30
```
Typical causes: object store down, wrong or expired credentials, network or DNS.

## Fix
Restore access to the object store (here: `docker start seaweedfs`). Postgres
keeps the unarchived WAL and retries on its own, with a growing delay.

## Verify
- Files waiting in `archive_status` drop to 0.
- `last_archived_time` is newer than `last_failed_time`.
- The alert resolves.
- WAL names in the bucket are continuous (no missing number).

## Reproduce
`docker stop seaweedfs`, write some orders, run `pg_switch_wal()` a few times,
wait for the alert, then `docker start seaweedfs`.

## Watch out
If the outage is long, unarchived WAL can fill the volume and Postgres stops
accepting writes. Fix archiving before the disk fills.
