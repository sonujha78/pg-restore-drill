#!/usr/bin/env bash
# Point-in-time recovery into a NEW cluster (orders-db-restore). Production is not touched.
set -uo pipefail
cd "$(dirname "$0")"
source markers.env
NS=app

TARGET=$(echo "$T_GOOD" | sed 's/ /T/; s/+00$/+00:00/')
echo "recovering to: $TARGET"

cat > restore-cluster.yaml << YAML
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: orders-db-restore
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
      recoveryTarget:
        targetTime: "$TARGET"
  externalClusters:
    - name: origin
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: pg-backups-store
          serverName: orders-db
YAML

START=$(date +%s)
kubectl apply -f restore-cluster.yaml
kubectl wait --for=condition=Ready cluster/orders-db-restore -n $NS --timeout=600s
END=$(date +%s)
echo "RESTORE_SECONDS=$((END-START))" | tee -a markers.env

echo
echo "rows expected (before disaster): $ROWS_BEFORE"
kubectl exec -n $NS orders-db-restore-1 -c postgres -- psql -U postgres -d app -tA -c \
  "SELECT 'rows in restored cluster: ' || count(*) || ', latest order: ' || max(created_at) FROM orders;"
kubectl exec -n $NS orders-db-restore-1 -c postgres -- psql -U postgres -d app -tA -c \
  "SELECT 'precious orders present: ' || count(*) FROM orders WHERE item LIKE 'precious-%';"
