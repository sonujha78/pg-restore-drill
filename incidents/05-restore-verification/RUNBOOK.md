# Incident 5: a backup exists but cannot be restored

## Symptom
Nothing. This is the dangerous one: backups "succeed" every night and you only
learn they are useless on the day you need them.

## Why the usual alerts miss it
`BackupFailed` and `BackupTooOld` read the Kubernetes `Backup` objects. Those say
`completed` as long as the backup job ended well, even if the files in the bucket
are later deleted, moved, expired by a lifecycle rule or corrupted.

## Detect
Restore regularly and automatically, and treat a failed restore as an incident:
```bash
./scripts/verify-restore.sh      # exit 0 = restorable, exit 1 = not restorable
```
It builds a throwaway cluster from the archive, checks the data, prints PASS or FAIL
and deletes the cluster. Run it on a schedule (CronJob or CI) and alert on exit code 1.

## Diagnose a FAIL
```bash
kubectl logs -n app -l cnpg.io/cluster=<restore-verify-name> --all-containers --tail=30
S3 s3 ls s3://pg-backups/<serverName>/base/        # are base backups there?
S3 s3 ls s3://pg-backups/<serverName>/wals/ --recursive | tail
```
In this drill the log said `backupCatalog: []` and `no target backup found`.

## Fix
Put the files back or take a new base backup immediately:
```bash
kubectl apply -f deploy/postgres/backup-first.yaml
```
Then run the verification again and make sure it passes.

## Reproduce
Move `orders-db-r2/base/` to another prefix in the bucket, run the script (FAIL),
move it back, run the script (PASS).

## Checks used
Restore finishes within the timeout, the table exists, rows are above zero, and the
restore is not more than a set number of rows behind production.
