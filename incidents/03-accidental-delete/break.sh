#!/usr/bin/env bash
# Incident 3: someone runs DELETE without WHERE on production.
# Records the last good moment so we can recover to it.
set -uo pipefail
cd "$(dirname "$0")"
NS=app
PRIMARY=$(kubectl get cluster orders-db -n $NS -o jsonpath='{.status.currentPrimary}')
q() { kubectl exec -n $NS "$PRIMARY" -c postgres -- psql -U postgres -d app -tA -c "$1"; }

for i in 1 2 3; do
  curl -s -X POST localhost:8080/orders -H 'Content-Type: application/json' \
    -d "{\"item\":\"precious-$i\",\"quantity\":$i}" > /dev/null
done
sleep 3

BEFORE=$(q "SELECT count(*) FROM orders;")
T_GOOD=$(q "SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS.US') || '+00';")
echo "rows before disaster: $BEFORE"
echo "last good moment:     $T_GOOD"
printf 'T_GOOD="%s"\nROWS_BEFORE=%s\n' "$T_GOOD" "$BEFORE" > markers.env

sleep 5
echo ">>> disaster: DELETE FROM orders; (no WHERE)"
q "DELETE FROM orders;" > /dev/null
T_BAD=$(q "SELECT to_char(clock_timestamp() AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS.US') || '+00';")
echo "disaster at:          $T_BAD"
printf 'T_BAD="%s"\n' "$T_BAD" >> markers.env

for i in 1 2; do
  curl -s -X POST localhost:8080/orders -H 'Content-Type: application/json' \
    -d "{\"item\":\"after-delete-$i\",\"quantity\":1}" > /dev/null
done
echo "rows now (what users see): $(q 'SELECT count(*) FROM orders;')"

# make sure the WAL holding the delete is archived
q "SELECT pg_switch_wal();" > /dev/null
sleep 15
echo "archiver: $(q 'SELECT last_archived_wal FROM pg_stat_archiver;')"
echo "replicas see the same empty table (HA does not help):"
for p in $(kubectl get pods -n $NS -l cnpg.io/cluster=orders-db -o name | sed 's|pod/||'); do
  [ "$p" = "$PRIMARY" ] && continue
  echo "  $p: $(kubectl exec -n $NS $p -c postgres -- psql -U postgres -d app -tA -c 'SELECT count(*) FROM orders;')"
done
