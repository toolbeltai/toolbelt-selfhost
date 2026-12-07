#!/usr/bin/env bash
# Prove the install end to end, as a person and an agent use it. Safe to re-run; works with the network unplugged.
#   ./smoke.sh
# Signs in as the admin from .env, then: services, capability cards, Health, a CSV upload queried with SQL, a table
# made in your Kinetica registered and asked about over MCP with a token, a PDF read and searched, the knowledge graph
# extracted from it. It leaves a workspace "Smoke test" and a schema toolbelt_smoke (one small table) in Kinetica; ./smoke.sh
# --clean drops the schema.
set -uo pipefail
cd "$(dirname "$0")"
# shellcheck disable=SC1091
set -a; . ./.env; set +a
S="http://127.0.0.1:${TOOLBELT_PORT:-3080}"; M="http://127.0.0.1:${TOOLBELT_MCP_PORT:-3100}"
ORIGIN="http://${HOST_IP}:${TOOLBELT_PORT:-3080}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok    $*"; }
bad() { echo "FAIL  $*"; fails=$((fails + 1)); }
j() { python3 -c "import json,sys; d=json.load(sys.stdin); print($1)" 2>/dev/null; }
api() { local m="$1" p="$2"; shift 2; curl -s -b "$T/jar" -c "$T/jar" -H "origin: $ORIGIN" -X "$m" "$@" "$S$p"; }
kin() { # one SQL statement in Kinetica as KINETICA_USER
  python3 - "$1" <<'PY'
import json, os, sys, urllib.request, urllib.error, base64
e = os.environ
req = urllib.request.Request(e["KINETICA_URL"] + "/execute/sql", json.dumps({"statement": sys.argv[1], "offset": 0, "limit": 10, "encoding": "json", "options": {}}).encode(),
  {"content-type": "application/json", "authorization": "Basic " + base64.b64encode(f"{e.get('KINETICA_USER') or 'admin'}:{e['KINETICA_PASSWORD']}".encode()).decode()})
try: r = json.load(urllib.request.urlopen(req, timeout=120))
except urllib.error.HTTPError as x: r = json.load(x)
if r["status"] != "OK": print(r["message"][:200]); sys.exit(1)
PY
}
mcp() { # mcp <token> <url path> <tool> <json args>: the tool's text result
  curl -s -m 300 -X POST "$M$2" -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' -H "authorization: Bearer $1" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$3\",\"arguments\":$4}}" \
    | python3 -c 'import json,sys
raw=sys.stdin.read(); line=next((l[5:] for l in raw.splitlines() if l.startswith("data:")), raw)
try: m=json.loads(line)
except Exception: print("ERROR " + raw[:300]); sys.exit()
if "error" in m: print("ERROR " + json.dumps(m["error"])[:300]); sys.exit()
r=m["result"]; print(("ERROR " if r.get("isError") else "") + "".join(c.get("text","") for c in r.get("content",[])))'
}

if [ "${1:-}" = --clean ]; then
  kin "DROP SCHEMA IF EXISTS toolbelt_smoke CASCADE" >/dev/null && echo "dropped the schema toolbelt_smoke in Kinetica"
  echo "delete the workspace \"Smoke test\" in the console (its tables and files go with it)"; exit 0
fi

# --- Services -----------------------------------------------------------------------------------------------------
for svc in postgres server mcp parser extractor; do
  st="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$(docker compose ps -q "$svc" 2>/dev/null)" 2>/dev/null)"
  case "$st" in "running healthy"|"running ") ok "$svc running" ;; "running starting") echo "wait  $svc still starting (the extractor waits for its model on disk; a first start downloads it)";; *) bad "$svc: ${st:-not running} (docker compose logs $svc)";; esac
done

# --- Sign in ------------------------------------------------------------------------------------------------------
code="$(api POST /api/auth/sign-in/username -o /dev/null -w '%{http_code}' -H 'content-type: application/json' \
  -d "$(python3 -c 'import json,os; e=os.environ; print(json.dumps({"username": e.get("TOOLBELT_ADMIN_USER") or "admin", "password": e["TOOLBELT_ADMIN_PASSWORD"]}))')")"
me="$(api GET /api/admin/me | j 'd.get("username","")')"
[ "$code" = 200 ] && [ "$me" = "${TOOLBELT_ADMIN_USER:-admin}" ] && ok "signed in as $me" || { bad "sign-in as ${TOOLBELT_ADMIN_USER:-admin} (HTTP $code)"; exit 1; }

# --- Cards and Health ---------------------------------------------------------------------------------------------
api GET /api/capabilities > "$T/cards.json"
for c in tables documents files vectors "chat model"; do
  s="$(j "{x['capability']: x for x in d['cards']}.get('$c',{}).get('state','missing')" < "$T/cards.json")"
  [ "$s" = on ] && ok "card $c on" || bad "card $c: $s ($(j "{x['capability']: x for x in d['cards']}.get('$c',{}).get('reason','')" < "$T/cards.json"))"
done
api GET /api/admin/doctor > "$T/doctor.json"
failing="$(j "', '.join(c.get('id') or c.get('name','?') for c in d.get('results',[]) if c.get('state')=='fail')" < "$T/doctor.json")"
[ -z "$failing" ] && [ -s "$T/doctor.json" ] && ok "Health: no failing check" || bad "Health: failing: ${failing:-no answer}"

# --- A workspace, a CSV, SQL --------------------------------------------------------------------------------------
ns="$(api GET /api/namespace | j "next((n['id'] for n in d['namespaces'] if n['name']=='Smoke test'), '')")"
[ -n "$ns" ] || ns="$(api POST /api/namespace -H 'content-type: application/json' -d '{"name":"Smoke test"}' | j "d.get('id') or d.get('namespace',{}).get('id','')")"
[ -n "$ns" ] && ok "workspace Smoke test ($ns)" || { bad "making a workspace"; exit 1; }
printf 'site_id,region,power_kw\nS1,north,12.5\nS2,south,7.25\nS3,north,9\n' > "$T/sites.csv"
table="$(api POST "/api/namespace/$ns/upload" -F "file=@$T/sites.csv" -F name=Sites | j "d['table']['schema']+'.'+d['table']['name']")"
sum="$(api POST /api/query/execute-sql -H 'content-type: application/json' -d "{\"namespaceId\":\"$ns\",\"sql\":\"SELECT sum(power_kw) AS kw FROM $table\"}" | j "d['data'][0]['kw']")"
[ "$sum" = 28.75 ] && ok "CSV uploaded into Kinetica ($table), SQL sum 28.75" || bad "CSV upload and SQL (got '${sum}')"

# --- A Kinetica table, registered and asked about over MCP with a token -------------------------------------------
token="$(api POST /api/tokens -H 'content-type: application/json' -d '{"name":"smoke"}' | j "d['token']")"
[ -n "$token" ] && ok "API token made" || bad "making an API token"
schema=toolbelt_smoke
kin "CREATE SCHEMA IF NOT EXISTS $schema" >/dev/null
kin "CREATE OR REPLACE TABLE $schema.smoke_sites (site_id VARCHAR(8), region VARCHAR(16), power_kw DOUBLE)" >/dev/null \
  && kin "INSERT INTO $schema.smoke_sites VALUES ('K1','east',4.5),('K2','east',5.5),('K3','west',10)" >/dev/null \
  && kin "GRANT SELECT ON TABLE $schema.smoke_sites TO tbu_$(echo "${TOOLBELT_ADMIN_USER:-admin}" | tr '[:upper:]' '[:lower:]')" >/dev/null \
  && ok "table smoke_sites made in Kinetica as ${KINETICA_USER:-admin}" || bad "making smoke_sites in Kinetica"
reg="$(mcp "$token" "/ns/$ns/mcp" toolbelt_register_table "{\"table\":\"$schema.smoke_sites\",\"description\":\"Sites and their power in kW\"}")"
case "$reg" in ERROR*) bad "registering ${schema}.smoke_sites over MCP: ${reg:0:200}" ;; *) ok "registered ${schema}.smoke_sites over MCP (the workspace's own MCP URL)" ;; esac
q="$(mcp "$token" "/ns/$ns/mcp" toolbelt_sql "{\"query\":\"SELECT sum(power_kw) AS kw FROM $schema.smoke_sites\"}")"
echo "$q" | grep -q '20' && ok "toolbelt_sql over MCP on the registered table (20 kW)" || bad "toolbelt_sql over MCP: ${q:0:200}"
a="$(mcp "$token" "/ns/$ns/mcp" toolbelt_ask '{"question":"What is the total power in kW of the sites in the east region of smoke_sites?"}')"
echo "$a" | grep -qE '\b10(\.0+)?\b' && ok "toolbelt_ask answered on the local model (10 kW in the east)" || bad "toolbelt_ask: ${a:0:700}"
[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$M/mcp" -H 'content-type: application/json' -d '{}')" = 401 ] && ok "MCP refuses a call without a token" || bad "MCP answered without a token"

# --- A PDF: read, searched, and the knowledge graph -----------------------------------------------------------------
python3 - "$T/runbook.pdf" <<'PY'
import sys
text = ["Substation runbook", "When transformer T4 at the Riverside substation overheats, open breaker B7.",
        "Then call Maria Lopez, the duty engineer at Northgrid Energy, on the hotline."]
ops = "BT /F1 12 Tf 72 720 Td 16 TL " + " ".join(f"({t}) Tj T*" for t in text) + " ET"
objs = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        f"<< /Length {len(ops)} >>\nstream\n{ops}\nendstream", "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
out, offs = b"%PDF-1.4\n", []
for i, o in enumerate(objs, 1):
    offs.append(len(out)); out += f"{i} 0 obj\n{o}\nendobj\n".encode()
x = len(out)
out += f"xref\n0 {len(objs)+1}\n0000000000 65535 f \n".encode() + b"".join(f"{o:010d} 00000 n \n".encode() for o in offs)
out += f"trailer\n<< /Size {len(objs)+1} /Root 1 0 R >>\nstartxref\n{x}\n%%EOF\n".encode()
open(sys.argv[1], "wb").write(out)
PY
up="$(api POST "/api/namespace/$ns/upload" -F "file=@$T/runbook.pdf" -F name=Runbook)"
if echo "$up" | grep -q '"kind":"document"'; then ok "PDF read ($(echo "$up" | j "d.get('parserPath','?')"), $(echo "$up" | j "d.get('chunks','?')") passage(s))"
elif echo "$up" | grep -q '"status":"in_progress"'; then ok "PDF accepted, read in the background (the parser was busy)"
else bad "PDF upload: ${up:0:200}"; fi
hit=""; for _ in $(seq 1 30); do
  hit="$(api POST /api/query/document-search -H 'content-type: application/json' -d "{\"namespaceId\":\"$ns\",\"query\":\"what do I do when the transformer overheats\",\"k\":3}")"
  echo "$hit" | grep -q 'breaker B7' && break; sleep 5
done
echo "$hit" | grep -q 'breaker B7' && ok "search finds the PDF's passage (breaker B7)" || bad "search for the PDF's passage: ${hit:0:200}"
n=0; for _ in $(seq 1 60); do
  n="$(api GET "/api/namespace/$ns/kg/entities?limit=50" | j "len(d.get('entities') or d.get('nodes') or [])")"; [ "${n:-0}" -gt 0 ] && break; sleep 10
done
[ "${n:-0}" -gt 0 ] && ok "knowledge graph: $n entities extracted from the PDF" || bad "knowledge graph: no entities after 10 minutes (docker compose logs extractor)"

echo
[ "$fails" = 0 ] && echo "All checks passed." || { echo "$fails check(s) failed."; exit 1; }
