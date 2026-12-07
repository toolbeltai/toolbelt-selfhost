#!/usr/bin/env bash
# Make tables or views you already have in Kinetica part of a Toolbelt workspace (made if missing), as the admin in
# .env. No data moves: Toolbelt records them and reads them in place.
#   ./register-tables.sh "<workspace name>" schema.table [schema.table ...]
# Prints the workspace's id and its MCP address for agents.
set -euo pipefail
cd "$(dirname "$0")"
[ $# -ge 2 ] || { echo "usage: $0 \"<workspace name>\" schema.table [schema.table ...]"; exit 2; }
# shellcheck disable=SC1091
set -a; . ./.env; set +a
WS="$1"; shift
S="http://127.0.0.1:${TOOLBELT_PORT:-3080}"; ORIGIN="http://${HOST_IP}:${TOOLBELT_PORT:-3080}"
jar="$(mktemp)"; trap 'rm -f "$jar"' EXIT
api() { local m="$1" p="$2"; shift 2; curl -s -b "$jar" -c "$jar" -H "origin: $ORIGIN" -H 'content-type: application/json' -X "$m" "$@" "$S$p"; }
api POST /api/auth/sign-in/username -o /dev/null \
  -d "$(python3 -c 'import json,os; e=os.environ; print(json.dumps({"username": e.get("TOOLBELT_ADMIN_USER") or "admin", "password": e["TOOLBELT_ADMIN_PASSWORD"]}))')"
ns="$(api GET /api/namespace | WS="$WS" python3 -c 'import json,os,sys; print(next((n["id"] for n in json.load(sys.stdin).get("namespaces",[]) if n["name"]==os.environ["WS"]), ""))')"
if [ -z "$ns" ]; then
  ns="$(api POST /api/namespace -d "$(WS="$WS" python3 -c 'import json,os; print(json.dumps({"name": os.environ["WS"]}))')" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("id") or d.get("namespace",{}).get("id",""))')"
fi
[ -n "$ns" ] || { echo "!! couldn't sign in or make the workspace (check TOOLBELT_ADMIN_PASSWORD in .env)"; exit 1; }
echo "workspace \"$WS\": $ns"
# The admin account reaches Kinetica as its own user, tbu_<name>; on a Kinetica with authorization on, that user needs
# SELECT on each table before it can be registered. Granted here as KINETICA_USER (a no-op where authorization is off).
grant() {
  python3 - "$1" "tbu_$(echo "${TOOLBELT_ADMIN_USER:-admin}" | tr '[:upper:]' '[:lower:]')" <<'PY'
import base64, json, os, sys, urllib.error, urllib.request
e = os.environ
q = f"GRANT SELECT ON TABLE {sys.argv[1]} TO {sys.argv[2]}"
req = urllib.request.Request(e["KINETICA_URL"] + "/execute/sql", json.dumps({"statement": q, "offset": 0, "limit": 1, "encoding": "json", "options": {}}).encode(),
  {"content-type": "application/json", "authorization": "Basic " + base64.b64encode(f"{e.get('KINETICA_USER') or 'admin'}:{e['KINETICA_PASSWORD']}".encode()).decode()})
try: r = json.load(urllib.request.urlopen(req, timeout=60))
except urllib.error.HTTPError as x: r = json.load(x)
if r.get("status") != "OK": print(f"  !! {q}: {r.get('message', '')[:160]}")
PY
}
for t in "$@"; do
  grant "$t"
  r="$(api POST "/api/namespace/$ns/asset/register-existing" -d "{\"table\":\"$t\"}")"
  echo "$r" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("  registered " + sys.argv[1] if d.get("asset") else "  !! " + sys.argv[1] + ": " + "; ".join(d.get("errors") or [json.dumps(d)[:200]]))' "$t"
done
echo "agents: http://${HOST_IP}:${TOOLBELT_MCP_PORT:-3100}/ns/$ns/mcp (with a token from the console)"
