#!/bin/bash
# Назначает обзорный дашборд домашней страницей (организация и пользователь admin).
set -euo pipefail
PASS="${1:?нужен пароль Grafana}"
DASH_UID="logger-ot-overview"
PORT=3300

kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana "$PORT:80" >/dev/null 2>&1 &
PF=$!
trap 'kill $PF 2>/dev/null || true' EXIT

code=000
for _ in $(seq 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -u "admin:$PASS" "http://localhost:$PORT/api/dashboards/uid/$DASH_UID" || true)
  [ "$code" = "200" ] && break
  sleep 5
done
[ "$code" = "200" ] || { echo "❌ дашборд $DASH_UID не появился в Grafana"; exit 1; }

BODY="{\"homeDashboardUID\":\"$DASH_UID\"}"
curl -fsS -u "admin:$PASS" -X PUT -H 'Content-Type: application/json' -d "$BODY" "http://localhost:$PORT/api/org/preferences" >/dev/null
curl -fsS -u "admin:$PASS" -X PUT -H 'Content-Type: application/json' -d "$BODY" "http://localhost:$PORT/api/user/preferences" >/dev/null

org=$(curl -fsS -u "admin:$PASS" "http://localhost:$PORT/api/org/preferences" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("homeDashboardUID",""))')
usr=$(curl -fsS -u "admin:$PASS" "http://localhost:$PORT/api/user/preferences" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("homeDashboardUID",""))')
[ "$org" = "$DASH_UID" ] && [ "$usr" = "$DASH_UID" ] || { echo "❌ не применилось: org=$org user=$usr"; exit 1; }
echo "✅ Домашний дашборд: $DASH_UID (org и user)"
