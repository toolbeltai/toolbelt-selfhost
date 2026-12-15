#!/usr/bin/env bash
# Toolbelt 0.3 light (any CPU box, hosted models): setup. Re-runnable: it keeps your data and accounts.
#
#   cp .env.example .env     # set TOOLBELT_ADMIN_PASSWORD and TOOLBELT_MODEL_API_KEY
#   ./setup.sh               # checks the model endpoint (and your Kinetica, if set), starts Toolbelt
#   ./smoke.sh               # proves it end to end
#
# Writes on every run, from .env: toolbelt.config.json, secrets/kinetica.json (only with KINETICA_URL), server.env
# (the licence key from licence.key). Change .env, not those files, then run ./setup.sh again.
set -euo pipefail
cd "$(dirname "$0")"
say() { echo "==> $*"; }
die() { echo "!! $*" >&2; exit 1; }
setenv() { # setenv KEY VALUE: rewrites that line of .env (works with BSD and GNU tools alike)
  python3 - "$1" "$2" <<'PY'
import re, sys
k, v = sys.argv[1], sys.argv[2]
s = open(".env").read()
s = re.sub(rf"(?m)^{re.escape(k)}=.*$", lambda m: f"{k}={v}", s) if re.search(rf"(?m)^{re.escape(k)}=", s) else s.rstrip("\n") + f"\n{k}={v}\n"
open(".env", "w").write(s)
PY
}

say "Toolbelt 0.3 light setup"
command -v docker >/dev/null || die "docker not found"
command -v python3 >/dev/null || die "python3 not found"
command -v curl >/dev/null || die "curl not found"
cv="$(docker compose version --short 2>/dev/null || echo 0)"
python3 -c 'import sys; v=[int(x) for x in sys.argv[1].lstrip("v").split(".")[:2]]; sys.exit(0 if v >= [2,24] else 1)' "$cv" 2>/dev/null \
  || die "Docker Compose 2.24 or later is needed (this is $cv)"
# The health checks probe every second while a service starts (start_interval): Compose 2.x refuses that on an older
# engine.
ev="$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo 0)"
python3 -c 'import sys; sys.exit(0 if int(sys.argv[1].split(".")[0]) >= 25 else 1)' "$ev" 2>/dev/null \
  || die "Docker Engine 25 or later is needed (this is $ev)"

# --- .env ---------------------------------------------------------------------------------------------------------
[ -f .env ] || { cp .env.example .env; chmod 600 .env; die "wrote .env from .env.example: set TOOLBELT_ADMIN_PASSWORD and TOOLBELT_MODEL_API_KEY in it, then run ./setup.sh again"; }
# shellcheck disable=SC1091
set -a; . ./.env; set +a
[ -n "${TOOLBELT_ADMIN_PASSWORD:-}" ] || die "set TOOLBELT_ADMIN_PASSWORD in .env (Toolbelt's first admin account)"
[ -n "${TOOLBELT_VERSION:-}" ] || die "set TOOLBELT_VERSION in .env (the release in .env.example is the tested one)"
if [ -z "${HOST_IP:-}" ]; then
  HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  [ -n "$HOST_IP" ] || HOST_IP="$(ipconfig getifaddr en0 2>/dev/null || true)"
  [ -n "$HOST_IP" ] || HOST_IP=localhost
  setenv HOST_IP "$HOST_IP"
  echo "   HOST_IP=${HOST_IP} (from this machine; change it in .env if the browser uses another address)"
fi
PORT="${TOOLBELT_PORT:-3080}"; MCP_PORT="${TOOLBELT_MCP_PORT:-3100}"
# The images are multi-arch (amd64 and arm64), so ARM machines run them natively. An older setup.sh forced x86
# emulation on ARM with this line in .env; drop it so the next start pulls the native images.
if grep -q '^DOCKER_DEFAULT_PLATFORM=linux/amd64$' .env 2>/dev/null; then
  sed -i.bak '/^DOCKER_DEFAULT_PLATFORM=linux\/amd64$/d' .env && rm -f .env.bak; unset DOCKER_DEFAULT_PLATFORM
  echo "   removed DOCKER_DEFAULT_PLATFORM=linux/amd64 from .env: the images run natively on this machine now"
fi

# --- Models -------------------------------------------------------------------------------------------------------
URL="${TOOLBELT_MODEL_URL:-}"; KEY="${TOOLBELT_MODEL_API_KEY:-}"
[ -n "$URL" ] || die "set TOOLBELT_MODEL_URL in .env: an OpenAI-compatible endpoint ending in /v1"
case "$URL" in *inference.toolbelt.ai*) [ -n "$KEY" ] || die "set TOOLBELT_MODEL_API_KEY in .env: the key for ${URL} (ask Toolbelt for one), or point TOOLBELT_MODEL_URL at your own endpoint" ;; esac
# The containers call the endpoint; this check runs here. host.docker.internal (a model server on this machine) is
# localhost from here.
HURL="${URL/host.docker.internal/localhost}"
say "Models at ${URL}"
auth=(); [ -n "$KEY" ] && auth=(-H "Authorization: Bearer ${KEY}")
code="$(curl -s -m 60 -o /tmp/tb-chat.$$ -w '%{http_code}' ${auth[@]+"${auth[@]}"} -H 'content-type: application/json' \
  -d "{\"model\":\"${TOOLBELT_CHAT_MODEL}\",\"messages\":[{\"role\":\"user\",\"content\":\"Say OK.\"}],\"max_tokens\":8}" "${HURL}/chat/completions" || true)"
case "$code" in
  200) echo "   chat model ${TOOLBELT_CHAT_MODEL} answers." ;;
  401|403) rm -f /tmp/tb-chat.$$; die "the endpoint refused the key (HTTP $code): check TOOLBELT_MODEL_API_KEY" ;;
  *) echo "   $(head -c 300 /tmp/tb-chat.$$ 2>/dev/null)"; rm -f /tmp/tb-chat.$$; die "the chat model ${TOOLBELT_CHAT_MODEL} didn't answer at ${URL} (HTTP ${code:-none}): check TOOLBELT_MODEL_URL and TOOLBELT_CHAT_MODEL" ;;
esac
rm -f /tmp/tb-chat.$$
dim="$(curl -s -m 60 ${auth[@]+"${auth[@]}"} -H 'content-type: application/json' -d "{\"model\":\"${TOOLBELT_EMBED_MODEL}\",\"input\":\"hello\"}" "${HURL}/embeddings" \
  | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"][0]["embedding"]))' 2>/dev/null || true)"
[ -n "$dim" ] || die "the embedding model ${TOOLBELT_EMBED_MODEL} didn't answer at ${URL}: check TOOLBELT_EMBED_MODEL"
if [ -z "${TOOLBELT_EMBED_DIM:-}" ]; then
  TOOLBELT_EMBED_DIM="$dim"; setenv TOOLBELT_EMBED_DIM "$dim"
elif [ "$TOOLBELT_EMBED_DIM" != "$dim" ]; then
  die "TOOLBELT_EMBED_DIM is ${TOOLBELT_EMBED_DIM} but ${TOOLBELT_EMBED_MODEL} returns ${dim} numbers: set it to ${dim} (on an install that already holds vectors, changing the embedding model means embedding again)"
fi
echo "   embedding model ${TOOLBELT_EMBED_MODEL} answers (${dim} dimensions)."

# --- Kinetica (optional) ------------------------------------------------------------------------------------------
if [ -n "${KINETICA_URL:-}" ]; then
  case "$KINETICA_URL" in *//localhost*|*//127.*) die "KINETICA_URL must be an address the containers reach (this machine's address), not localhost" ;; esac
  [ -n "${KINETICA_PASSWORD:-}" ] || die "set KINETICA_PASSWORD in .env (the password of KINETICA_USER)"
  say "Kinetica at ${KINETICA_URL} as ${KINETICA_USER:-admin}"
  kq="$(printf 'user = "%s:%s"\n' "${KINETICA_USER:-admin}" "$KINETICA_PASSWORD" | curl -s -K - -m 15 -o /dev/null -w '%{http_code}' \
    -H 'content-type: application/json' -d '{"options":{}}' "${KINETICA_URL}/show/system/status" || true)"
  case "$kq" in
    200) echo "   signs in." ;;
    401|403) die "Kinetica refused ${KINETICA_USER:-admin}'s password (HTTP $kq): check KINETICA_USER and KINETICA_PASSWORD" ;;
    *) die "Kinetica didn't answer at ${KINETICA_URL} (HTTP ${kq:-none}): check KINETICA_URL and that it is running" ;;
  esac
else
  echo "==> Data in the bundled Postgres (KINETICA_URL is blank)"
fi

# --- Toolbelt's settings, from .env -------------------------------------------------------------------------------
# The server runs as uid 10001 and reads these read-only, so they are readable by it (as .env is by anyone who can run
# docker here). The model key is not in them: the server gets it from .env as TOOLBELT_MODEL_API_KEY.
mkdir -p secrets && chmod 755 secrets
settings() { { cat toolbelt.config.json secrets/kinetica.json server.env 2>/dev/null || true; } | cksum; }
before="$(settings)"
HOST_IP="$HOST_IP" PORT="$PORT" MCP_PORT="$MCP_PORT" python3 - <<'PY'
import json, os
e = os.environ
c = {
  "install": "compose",
  "plugins": ["@toolbelt/engine-postgres"],
  "disabled": [],
  "filestore": {"use": "@toolbelt/filestore-local", "config": {"root": "/data/files"}},
  "services": {"server": "http://server:8080", "mcp": "http://mcp:8000"},
  "publicUrl": f"http://{e['HOST_IP']}:{e['PORT']}",
  "mcpPublicUrl": f"http://{e['HOST_IP']}:{e['MCP_PORT']}/mcp",
  "preflight": {"strict": True},
  "auth": {"admins": [e.get("TOOLBELT_ADMIN_USER") or "admin"]},
  "model": {"use": "@toolbelt/model-openai", "config": {"baseUrl": e["TOOLBELT_MODEL_URL"], "model": e["TOOLBELT_CHAT_MODEL"]}},
  "embedder": {"use": "@toolbelt/embedder-openai", "config": {"baseUrl": e["TOOLBELT_MODEL_URL"], "model": e["TOOLBELT_EMBED_MODEL"], "dimension": int(e["TOOLBELT_EMBED_DIM"])}},
}
if e.get("KINETICA_URL"):
    # Tables, documents, vectors and graphs in Kinetica; files in KiFS under the folder "toolbelt".
    c["plugins"].append("@toolbelt/engine-kinetica")
    c["filestore"] = {"use": "@toolbelt/engine-kinetica", "config": {"root": "toolbelt", "connection": "kinetica"}}
    c["connections"] = {"kinetica": {"engine": "engine-kinetica", "settings": {"url": e["KINETICA_URL"], "user": e.get("KINETICA_USER") or "admin"},
        "secretFile": "/etc/toolbelt/secrets/kinetica.json", "defaultFor": ["tables", "documents", "vectors", "graph"]}}
    json.dump({"password": e["KINETICA_PASSWORD"]}, open("secrets/kinetica.json", "w"))
elif os.path.exists("secrets/kinetica.json"):
    os.remove("secrets/kinetica.json")
json.dump(c, open("toolbelt.config.json", "w"), indent=2)
PY
chmod 644 toolbelt.config.json; [ -f secrets/kinetica.json ] && chmod 644 secrets/kinetica.json
# server.env: the licence key (licence.key beside this file), read by the Enterprise image.
{ [ -s licence.key ] && echo "TOOLBELT_LICENSE_KEY=$(tr -d ' \r\n' < licence.key)"; true; } > server.env
chmod 600 server.env
changed=""; [ "$before" != "$(settings)" ] && changed=1

# --- Start --------------------------------------------------------------------------------------------------------
say "Starting Toolbelt ${TOOLBELT_VERSION} (the first start downloads the images, about 4 GB)"
running="$(docker compose ps -q server 2>/dev/null || true)"
docker compose up -d --pull always
# Settings changed on an install that was already running: the server and the MCP server read them only at start.
[ -n "$changed" ] && [ -n "$running" ] && docker compose up -d --force-recreate --no-deps server mcp >/dev/null
printf '   waiting for the server'
for _ in $(seq 1 120); do
  [ "$(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q server)" 2>/dev/null)" = healthy ] && break; printf .; sleep 5
done; echo
[ "$(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q server)" 2>/dev/null)" = healthy ] \
  || { docker compose logs --tail 30 server; die "the server didn't start: its log above says why (docker compose logs server)"; }

S="http://127.0.0.1:${PORT}"
# The first admin account (only when the install has none; later runs leave accounts alone).
code="$(curl -s -o /dev/null -w '%{http_code}' -H 'content-type: application/json' -H "origin: http://${HOST_IP}:${PORT}" \
  -d "$(python3 -c 'import json,os; e=os.environ; print(json.dumps({"name": e.get("TOOLBELT_ADMIN_USER") or "admin", "username": e.get("TOOLBELT_ADMIN_USER") or "admin", "email": e["TOOLBELT_ADMIN_EMAIL"], "password": e["TOOLBELT_ADMIN_PASSWORD"]}))')" \
  "$S/api/auth/sign-up/email" || true)"
[ "$code" = 200 ] && echo "   created the admin account ${TOOLBELT_ADMIN_USER:-admin}"

echo
say "Up: http://${HOST_IP}:${PORT}  (sign in as ${TOOLBELT_ADMIN_USER:-admin})"
echo "    Agents: http://${HOST_IP}:${MCP_PORT}/mcp with a token from the console (Connect)"
echo "    The extractor downloads its model on its first start and loads it on first use. Next: ./smoke.sh"
