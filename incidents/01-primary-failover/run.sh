#!/usr/bin/env bash
# Incident 1: kill the primary Postgres pod while k6 is writing orders.
# Needs: kubectl port-forward -n app svc/orders-api 8080:80 running.
set -uo pipefail
cd "$(dirname "$0")/../.."
NS=app

OLD=$(kubectl get cluster orders-db -n $NS -o jsonpath='{.status.currentPrimary}')
echo "primary before: $OLD"
BEFORE=$(curl -s localhost:8080/orders/count)
echo "orders before:  $BEFORE"

docker run --rm --network host -e DURATION=90s \
  -v "$PWD/scripts/k6":/scripts grafana/k6 run /scripts/load.js > /tmp/k6-inc1.txt 2>&1 &
K6PID=$!
sleep 20

( while true; do
    code=$(curl -s -o /dev/null -m 2 -w '%{http_code}' -X POST localhost:8080/orders \
      -H 'Content-Type: application/json' -d '{"item":"probe","quantity":1}')
    echo "$(date +%s.%N) $code"
    sleep 0.25
  done ) > /tmp/probe-inc1.txt &
PROBE=$!
sleep 5

KILL=$(date +%s.%N)
echo ">>> killing $OLD now"
kubectl delete pod "$OLD" -n $NS --grace-period=0 --force 2>&1 | tail -1

sleep 55
kill $PROBE 2>/dev/null
wait $K6PID

echo
echo "=== write downtime seen by probe ==="
awk -v k="$KILL" '$1>=k && $2!=201 {if(!f)f=$1; l=$1; n++}
  END{ if(n) printf "first failure +%.1fs after kill, last failure +%.1fs, window %.1fs, failed probes %d\n", f-k, l-k, l-f, n; else print "no failed probes" }' /tmp/probe-inc1.txt

echo
echo "=== k6 ==="
grep -E "http_req_failed|http_req_duration|http_reqs|order created" /tmp/k6-inc1.txt

echo
kubectl wait --for=condition=Ready cluster/orders-db -n $NS --timeout=300s
kubectl get cluster -n $NS
echo "orders after: $(curl -s localhost:8080/orders/count)"
