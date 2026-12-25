# Incident 1: primary Postgres pod dies under load

## Symptom
Writes to `POST /orders` return 503, k6 error rate jumps, p95 latency reaches seconds.

## Detect
- `kubectl get cluster -n app` shows the cluster not healthy and `PRIMARY` changing.
- Alert `PostgresInstanceDown` fires after 2 minutes if an instance stays down.

## Diagnose
```bash
kubectl get cluster orders-db -n app
kubectl get pods -n app -o wide
kubectl describe cluster orders-db -n app | tail -30
```

## Fix
CloudNativePG promotes the most up-to-date replica on its own. The old primary
is rebuilt and rejoins as a replica. No manual step is needed unless the cluster
stays unhealthy.

## Verify
```bash
kubectl wait --for=condition=Ready cluster/orders-db -n app --timeout=300s
curl -s localhost:8080/orders/count
```

## Reproduce
`./incidents/01-primary-failover/run.sh` (needs the port-forward on 8080).

## Result (this lab)
See `docs/results.md`.
