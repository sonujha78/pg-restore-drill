#!/usr/bin/env bash
# Incident 4: the whole Kubernetes cluster is lost. Only the object store survives.
set -uo pipefail
cd "$(dirname "$0")"

# a few fresh writes right before the disaster, NOT waiting for WAL archiving
for i in 1 2 3 4 5; do
  curl -s -X POST localhost:8080/orders -H 'Content-Type: application/json' \
    -d "{\"item\":\"last-minute-$i\",\"quantity\":1}" > /dev/null
done
COUNT=$(curl -s localhost:8080/orders/count)
ROWS=$(echo "$COUNT" | python3 -c "import sys,json; print(json.load(sys.stdin)['count'])")
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "rows at the moment of disaster: $ROWS"
echo "time:                           $NOW"
printf 'ROWS_AT_DISASTER=%s\nT_DISASTER=%s\n' "$ROWS" "$NOW" > markers.env

echo ">>> destroying the cluster"
pkill -f "kubectl port-forward" 2>/dev/null
START=$(date +%s)
kind delete cluster --name pgdr
echo "DISASTER_AT_EPOCH=$START" >> markers.env

echo
echo "=== what survived ==="
docker ps --format '{{.Names}}  {{.Status}}' | grep seaweedfs
docker run --rm --network kind --env-file ../../secrets/s3.env \
  -e AWS_DEFAULT_REGION=us-east-1 amazon/aws-cli \
  --endpoint-url http://seaweedfs:8333 s3 ls s3://pg-backups/orders-db/base/ | tail -5
echo "kubectl now says:"
kubectl get nodes 2>&1 | head -2
