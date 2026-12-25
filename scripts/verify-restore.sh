#!/usr/bin/env bash
# Proves that the backups can really be restored: builds a throwaway cluster from the
# object store, checks the data, reports PASS or FAIL, then deletes the cluster.
# Exit code 0 = restorable, 1 = not restorable.
set -uo pipefail
NS=app
SERVER=${SERVER_NAME:-orders-db-r2}     # which archive to restore from
TIMEOUT=${TIMEOUT:-420}                  # seconds to wait for the restore
TOLERANCE=${TOLERANCE:-20}               # rows the restore may lag behind production
NAME="restore-verify-$(date +%H%M%S)"

cleanup() { kubectl delete cluster "$NAME" -n $NS --ignore-not-found --wait=false > /dev/null 2>&1; }
trap cleanup EXIT

PRIMARY=$(kubectl get cluster orders-db -n $NS -o jsonpath='{.status.currentPrimary}')
PROD_ROWS=$(kubectl exec -n $NS "$PRIMARY" -c postgres -- psql -U postgres -d app -tA -c "SELECT count(*) FROM orders;")

kubectl apply -f - > /dev/null << YAML
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: $NAME
  namespace: $NS
spec:
  instances: 1
  imageName: ghcr.io/cloudnative-pg/postgresql:17
  storage:
    size: 2Gi
  resources:
    requests:
      cpu: 100m
      memory: 256Mi
    limits:
      memory: 512Mi
  bootstrap:
    recovery:
      source: origin
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: pg-backups-store
          serverName: $SERVER
YAML

START=$(date +%s)
echo "restoring archive '$SERVER' into temporary cluster $NAME ..."
if ! kubectl wait --for=condition=Ready "cluster/$NAME" -n $NS --timeout="${TIMEOUT}s" > /dev/null 2>&1; then
  echo "RESULT: FAIL - the restore did not finish within ${TIMEOUT}s"
  kubectl logs -n $NS -l "cnpg.io/cluster=$NAME" --all-containers --tail=8 2>/dev/null | cut -c1-220
  exit 1
fi
SECS=$(( $(date +%s) - START ))

q() { kubectl exec -n $NS "$NAME-1" -c postgres -- psql -U postgres -d app -tA -c "$1" 2>/dev/null; }
ROWS=$(q "SELECT count(*) FROM orders;")
LATEST=$(q "SELECT max(created_at) FROM orders;")

echo "restore time:        ${SECS}s"
echo "rows in restore:     ${ROWS:-none}"
echo "rows in production:  $PROD_ROWS"
echo "latest order seen:   $LATEST"

if [ -z "${ROWS:-}" ] || [ "$ROWS" -le 0 ]; then
  echo "RESULT: FAIL - restored database is empty or unreadable"; exit 1
fi
if [ $(( PROD_ROWS - ROWS )) -gt "$TOLERANCE" ]; then
  echo "RESULT: FAIL - restore is more than $TOLERANCE rows behind production"; exit 1
fi
echo "RESULT: PASS - backup restored in ${SECS}s, data looks complete"
