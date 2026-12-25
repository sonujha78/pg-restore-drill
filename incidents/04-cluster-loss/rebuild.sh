#!/usr/bin/env bash
# Rebuild everything from the repo + the object store after the cluster is lost.
set -uo pipefail
cd "$(dirname "$0")/../.."
source incidents/04-cluster-loss/markers.env
T0=$(date +%s)
lap() { echo "[+$(( $(date +%s) - T0 ))s] $1"; }

kind create cluster --config deploy/kind/kind-config.yaml
lap "kind cluster up"

helm install cert-manager jetstack/cert-manager --version v1.22.0 \
  -n cert-manager --create-namespace --set crds.enabled=true --wait --timeout 5m > /dev/null
helm install cnpg cnpg/cloudnative-pg --version 0.30.0 \
  -n cnpg-system --create-namespace --wait --timeout 5m > /dev/null
helm install plugin-barman-cloud cnpg/plugin-barman-cloud --version 0.9.0 \
  -n cnpg-system --wait --timeout 5m > /dev/null
lap "cert-manager, operator and backup plugin ready"

kubectl create namespace app
set -a; . secrets/s3.env; set +a
kubectl create secret generic s3-creds -n app \
  --from-literal=ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID" \
  --from-literal=ACCESS_SECRET_KEY="$AWS_SECRET_ACCESS_KEY"
kubectl apply -f deploy/postgres/objectstore.yaml
kubectl apply -f deploy/postgres/cluster-recovery.yaml
lap "recovery started"

until kubectl get pod orders-db-1 -n app > /dev/null 2>&1; do sleep 3; done
kubectl wait --for=condition=Ready pod/orders-db-1 -n app --timeout=900s
lap "recovered primary is ready"

ROWS=$(kubectl exec -n app orders-db-1 -c postgres -- psql -U postgres -d app -tA -c "SELECT count(*) FROM orders;")
echo "rows after recovery: $ROWS   (at the moment of disaster: $ROWS_AT_DISASTER)"
echo "rows lost:           $((ROWS_AT_DISASTER - ROWS))"

kind load docker-image orders-api:0.1.1 --name pgdr > /dev/null 2>&1
kubectl apply -f deploy/app/orders-api.yaml
kubectl rollout status deployment/orders-api -n app --timeout=180s
lap "app ready"

kubectl wait --for=condition=Ready cluster/orders-db -n app --timeout=600s
lap "all 3 database instances healthy"
kubectl get cluster -n app
echo "REBUILD_SECONDS=$(( $(date +%s) - T0 ))" >> incidents/04-cluster-loss/markers.env

# After recovery: the new cluster archives to a NEW serverName with no base backup yet.
# Take one now, otherwise the rebuilt cluster itself cannot be restored.
kubectl apply -f deploy/postgres/backup-first.yaml
kubectl apply -f deploy/postgres/scheduled-backup.yaml
kubectl wait --for=jsonpath='{.status.phase}'=completed backup/first-backup -n app --timeout=300s
