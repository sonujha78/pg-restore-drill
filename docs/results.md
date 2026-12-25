# Results

All numbers are from a single-machine kind lab (4 nodes). They show how the procedures behave, not production capacity.

## Baseline (no incident)

Load: `scripts/k6/load.js`, 20 requests/s for 60 s, `POST /orders`.

| Metric | Value |
| --- | --- |
| Requests | 1201 |
| Failed | 0 (0.00%) |
| Latency avg | 8.16 ms |
| Latency p95 | 9.66 ms |
| Rows in DB after test | 1206 (5 earlier + 1201) |

## Incidents

### Incident 1: primary pod killed under load

Load: 20 requests/s, primary `orders-db-1` force-deleted 25 s into a 90 s run.

| Metric | Value |
| --- | --- |
| New primary | `orders-db-2` (automatic) |
| Write failures seen by a 4/s probe | from +2.4 s to +27.4 s after the kill (about 25 s) |
| k6 requests failed | 334 of 1609 (20.75%) |
| k6 latency p95 | 4.01 s (baseline 9.66 ms) |
| Confirmed writes lost | 0 (112 confirmed probe writes; DB had 1 extra row from a request that timed out on the client but committed) |

Target was failover within 60 s: met.

### Incident 2: WAL archiving fails (object store down)

Object store stopped at 04:35:55 UTC, started again at 04:43:42 UTC.

| Metric | Value |
| --- | --- |
| User impact | None, writes kept succeeding |
| `failed_count` after about 45 s | 4 (3 WAL files waiting) |
| `WalArchivingFailing` firing | 04:42:33 UTC, about 6 min 38 s after the break (target 10 min) |
| Catch-up after restart | Alert resolved at 04:45:08 UTC (about 1.5 min; Postgres retries with backoff) |
| After recovery | 0 files waiting, no gap in the WAL chain in the bucket |

Lesson: the failure is invisible to users, so detection depends entirely on the alert.

### Incident 3: `DELETE FROM orders;` without WHERE

| Metric | Value |
| --- | --- |
| Rows before the disaster | 2601 |
| Rows visible after (primary and replicas) | 2 (replication copied the delete) |
| Recovery target | 04:52:35 UTC, 6 s before the delete |
| Time for the recovery cluster to become Ready | 49 s (tiny dataset, so not a capacity figure) |
| Rows in the recovered cluster | 2601, exactly the same |
| After copying back | 2603 (2601 restored + 2 orders written after the delete), none lost |
| First write after repair | id 2664, above the sequence value, no collision |

Notes: high availability did not help, only backup plus WAL did. The repair
copied data back instead of swapping clusters, so writes made after the delete
were kept.

### Incident 4: the whole Kubernetes cluster is deleted

Only the repo and the object store survive.

| Metric | Value |
| --- | --- |
| Rows at the moment of disaster | 2609 |
| Rows after recovery | 2604 |
| Rows lost | 5 (the last 5 orders, not yet archived) |
| Time from nothing to a healthy 3-instance database plus 2 app pods | 492 s (about 8 min 12 s, fully scripted) |
| Recovery source | one base backup (from the day before) plus the WAL chain, across 2 timelines |
| After recovery | new timeline 3, archiving to a new serverName, then a fresh base backup |

Findings:
- RPO is not zero. Backup plus WAL archiving loses what was not yet archived.
- The daily 02:00 UTC backup never ran overnight (the laptop was probably asleep, not verified), so recovery had to replay about a day of WAL. It still worked.
- After recovery, the new cluster had no base backup of its own until one was taken by hand. `rebuild.sh` now does it.
- Monitoring and alerts are not rebuilt by `rebuild.sh` yet.

### Incident 5: backups exist but cannot be restored

| Step | Result |
| --- | --- |
| `verify-restore.sh` on healthy backups | PASS in 49 s, 2605 rows restored, 2605 in production |
| Base backups moved away from the bucket path | Kubernetes `Backup` objects still showed `completed`, so the backup alerts stayed quiet |
| `verify-restore.sh` after the sabotage | FAIL, exit code 1 (`backupCatalog: []`, `no target backup found`) |
| Backups moved back | PASS again, 49 s |

Lesson: a completed backup job is not proof of a working restore. Only an actual restore is.
