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

Filled in as each incident is reproduced.
