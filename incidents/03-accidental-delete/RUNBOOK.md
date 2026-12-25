# Incident 3: accidental DELETE without WHERE

## Symptom
A table is suddenly empty or missing rows. Replicas show the same, because
replication copies the delete. Failover does not help.

## First move
Do not guess. Find out the exact time the bad statement ran (application logs,
audit log, or `pg_stat_statements`) and pick the last good moment just before it.
If possible, stop the writers or put the app in read-only mode.

## Recover (point-in-time recovery into a NEW cluster)
Production is not touched. A separate cluster is built from the base backup and
the archived WAL, and replay stops at the target time.

```yaml
bootstrap:
  recovery:
    source: origin
    recoveryTarget:
      targetTime: "2026-12-25T04:52:35.481914+00:00"   # last good moment, RFC 3339
externalClusters:
  - name: origin
    plugin:
      name: barman-cloud.cloudnative-pg.io
      parameters:
        barmanObjectName: pg-backups-store
        serverName: orders-db
```
Full manifest: `restore-cluster.yaml`. Script: `restore.sh`.

## Verify before touching production
- Row count matches what it was before the disaster.
- Known records are present, records created after the target are absent.

## Repair production
Production kept taking writes after the delete, so do not swap clusters. Copy
only the lost data back, in one transaction so it is all or nothing:
```bash
kubectl exec -n app orders-db-restore-1 -c postgres -- \
  pg_dump -U postgres -d app --data-only --table=orders \
  | kubectl exec -i -n app $PRIMARY -c postgres -- \
  psql -U postgres -d app -1 -v ON_ERROR_STOP=1
```
Then check: counts, a few known rows, and that a new write gets an ID above the
current max (the dump also moved the sequence).

## Clean up
`kubectl delete cluster orders-db-restore -n app`

## Reproduce
`./break.sh` then `./restore.sh`.

## Watch out
- A restore target must be inside archived WAL. Run `pg_switch_wal()` and wait for
  the archiver before relying on the latest minutes.
- Check foreign keys and other tables that reference the restored one.
- The restore time here is for a tiny database. Real size changes it a lot.
