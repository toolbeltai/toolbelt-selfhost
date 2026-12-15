#!/usr/bin/env bash
# Toolbelt 0.3 on x86 + NVIDIA GPU, with your Kinetica: setup. Re-runnable: it keeps what is already there.
#
#   cp .env.example .env     # set KINETICA_URL, KINETICA_PASSWORD, TOOLBELT_ADMIN_PASSWORD
#   ./setup.sh               # checks Kinetica, starts Ollama on the GPU with the models, starts Toolbelt
#   ./smoke.sh               # proves it end to end
#
# Writes once (delete one to have it written again): toolbelt.config.json, secrets/kinetica.json. Writes on every run:
# server.env (the licence key from licence.key, the model key from LLM_API_KEY). Nothing changes in your Kinetica's configuration: Toolbelt signs in as KINETICA_USER.
# Offline: load the bundle first (../lib/offline-load.sh); then nothing here reaches the internet.
set -euo pipefail
cd "$(dirname "$0")"
say() { echo "==> $*"; }
die() { echo "!! $*" >&2; exit 1; }

say "Toolbelt 0.3 (x86 + GPU) setup"
command -v docker >/dev/null || die "docker not found"
command -v python3 >/dev/null || die "python3 not found"
cv="$(docker compose version --short 2>/dev/null || echo 0)"
python3 -c 'import sys; v=[int(x) for x in sys.argv[1].lstrip("v").split(".")[:2]]; sys.exit(0 if v >= [2,24] else 1)' "$cv" 2>/dev/null \
  || die "Docker Compose 2.24 or later is needed (this is $cv)"
# The health checks probe every second while a service starts (start_interval): Compose 2.x refuses that on an older
# engine, and a newer Compose would fall back to one probe every 30 s, so each service would wait up to 30 s longer.
ev="$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo 0)"
python3 -c 'import sys; sys.exit(0 if int(sys.argv[1].split(".")[0]) >= 25 else 1)' "$ev" 2>/dev/null \
  || die "Docker Engine 25 or later is needed (this is $ev)"

# --- .env ---------------------------------------------------------------------------------------------------------
[ -f .env ] || { cp .env.example .env; chmod 600 .env; die "wrote .env from .env.example: set KINETICA_URL, KINETICA_PASSWORD and TOOLBELT_ADMIN_PASSWORD in it, then run ./setup.sh again"; }
# shellcheck disable=SC1091
set -a; . ./.env; set +a
if [ -z "${HOST_IP:-}" ]; then
  HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [ -n "$HOST_IP" ] || die "set HOST_IP in .env to this PC's fixed address"
  sed -i "s|^HOST_IP=.*|HOST_IP=${HOST_IP}|" .env
  echo "   HOST_IP=${HOST_IP} (from this machine; change it in .env if the browser uses another address)"
fi
case "${KINETICA_URL:-}" in ""|*"<kinetica-host>"*) die "set KINETICA_URL in .env: an IP address or hostname this PC can reach (not localhost), e.g. http://10.1.2.3:9191" ;; esac
[ -n "${KINETICA_PASSWORD:-}" ] || die "set KINETICA_PASSWORD in .env (the password of KINETICA_USER)"
[ -n "${TOOLBELT_ADMIN_PASSWORD:-}" ] || die "set TOOLBELT_ADMIN_PASSWORD in .env (Toolbelt's first admin account)"
case "$KINETICA_URL" in *//localhost*|*//127.*) die "KINETICA_URL must be an address the containers reach (the PC's address), not localhost" ;; esac
LLM_BASE_URL="${LLM_BASE_URL:-http://${HOST_IP}:11434/v1}"
EMBED_BASE_URL="${EMBED_BASE_URL:-$LLM_BASE_URL}"

# --- Kinetica -----------------------------------------------------------------------------------------------------
say "Kinetica at ${KINETICA_URL} as ${KINETICA_USER:-admin}"
kq="$(printf 'user = "%s:%s"\n' "${KINETICA_USER:-admin}" "$KINETICA_PASSWORD" | curl -s -K - -m 15 -o /dev/null -w '%{http_code}' \
  -H 'content-type: application/json' -d '{"options":{}}' "${KINETICA_URL}/show/system/status" || true)"
case "$kq" in
  200) echo "   signs in." ;;
  401|403) die "Kinetica refused ${KINETICA_USER:-admin}'s password (HTTP $kq): check KINETICA_USER and KINETICA_PASSWORD" ;;
  *) die "Kinetica didn't answer at ${KINETICA_URL} (HTTP ${kq:-none}): check KINETICA_URL and that it is running" ;;
esac

# --- Models -------------------------------------------------------------------------------------------------------
if [ "${LOCAL_OLLAMA:-true}" = true ]; then
  echo "==> Checking containers can see the GPU (--gpus all)"
  docker run --rm --gpus all nvidia/cuda:12.1.0-base-ubuntu22.04 nvidia-smi -L >/dev/null 2>&1 \
    || die "containers can't reach the GPU: install the NVIDIA Container Toolkit, then: sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker"
fi
if [ "${LOCAL_OLLAMA:-true}" = true ]; then
  echo "==> Local models (Ollama on the GPU)"
  # Something else (Ollama installed on Windows, reached through WSL's mirrored
  # networking; a native Linux Ollama) already holding the port would make our
  # container fail to start. Say so instead.
  if [ -z "$(docker ps --filter name='^ollama$' --format '{{.Names}}')" ] &&
     (exec 3<>/dev/tcp/127.0.0.1/11434) 2>/dev/null; then
    echo "!! Port 11434 is already in use by something other than this setup's Ollama"
    echo "   container (an Ollama installed on this PC or on Windows?). Either:"
    echo "     - use it: in .env set LOCAL_OLLAMA=false and LLM_BASE_URL=http://${HOST_IP}:11434/v1"
    echo "       (see 'Already serving models?' in README.md), then re-run ./setup.sh; or"
    echo "     - stop it to free port 11434, then re-run ./setup.sh."
    exit 1
  fi
  # Pinned (gemma4 needs Ollama >= 0.30.9) so an offline box runs exactly the
  # build that was bundled. Models live in the `ollama` volume and survive
  # container recreates, upgrades and reboots.
  OLLAMA_IMAGE=ollama/ollama:0.40.16
  # CONTEXT_LENGTH: the agent sends 30K+ token prompts; Ollama's small default
  #   context would cut them off without an error.
  # FLASH_ATTENTION + KV_CACHE_TYPE=q8_0: halve the memory that long context costs.
  # KEEP_ALIVE=-1: a loaded model stays on the GPU (no cold load per question).
  OLLAMA_ENV=(-e OLLAMA_CONTEXT_LENGTH=65536 -e OLLAMA_FLASH_ATTENTION=1
              -e OLLAMA_KV_CACHE_TYPE=q8_0 -e OLLAMA_KEEP_ALIVE=-1)
  # Its log rotated like Toolbelt's containers: at most 30 MB.
  OLLAMA_LOG=(--log-driver json-file --log-opt max-size=10m --log-opt max-file=3)
  if docker ps -a --format '{{.Names}}' | grep -qx ollama; then
    have="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' ollama)"
    vol="$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/root/.ollama"}}{{.Name}}{{end}}{{end}}' ollama)"
    for e in "${OLLAMA_ENV[@]}"; do
      [ "$e" = -e ] && continue
      grep -qxF -- "$e" <<<"$have" || { stale=1; break; }
    done
    [ -n "$(docker inspect -f '{{index .HostConfig.LogConfig.Config "max-size"}}' ollama)" ] || stale=1
    if [ -n "${stale:-}" ] && [ "$vol" != ollama ]; then
      echo "!! The existing 'ollama' container keeps its models outside the 'ollama' volume,"
      echo "   so it is left as is. Recreate it yourself with the settings above to use long context."
      docker start ollama >/dev/null 2>&1 || true
    elif [ -n "${stale:-}" ]; then
      echo "   recreating Ollama with the long-context settings and a rotated log (models stay in the 'ollama' volume)…"
      docker rm -f ollama >/dev/null
    else
      docker start ollama >/dev/null 2>&1 || true        # exists (running or stopped) → ensure up
    fi
  fi
  if ! docker ps -a --format '{{.Names}}' | grep -qx ollama; then
    echo "   starting Ollama…"
    docker run -d --name ollama --restart unless-stopped --gpus all "${OLLAMA_ENV[@]}" "${OLLAMA_LOG[@]}" \
      -p 11434:11434 -v ollama:/root/.ollama "${OLLAMA_IMAGE}" >/dev/null
  fi
  printf '   waiting for Ollama'                          # ready before we pull
  for _ in $(seq 1 30); do curl -fsS http://localhost:11434/api/tags >/dev/null 2>&1 && break; printf .; sleep 2; done; echo
  # Pull only what is missing, so a re-run on an offline box doesn't fail here.
  for m in "${SLM_CHAT_MODEL}" "${SLM_EMBED_MODEL}"; do
    if docker exec ollama ollama show "$m" >/dev/null 2>&1; then
      echo "   model $m present."
    else
      echo "   pulling $m…"
      docker exec ollama ollama pull "$m"
    fi
  done

  unload(){ curl -fsS http://localhost:11434/api/generate -d "{\"model\":\"$1\",\"keep_alive\":0}" >/dev/null 2>&1 || true; }
  # The embedder gets a 4,096-token context on every machine. As pulled it takes Ollama's long context (40,960 tokens,
  # its maximum): ~3 GB of cache for passages the server caps at 4,000 characters, which is at most ~4,000 tokens
  # (measured: numbers or ids, one token a character; prose is ~800). 4,096 holds the longest whole. The model keeps
  # its name, so .env and Admin -> Settings don't change. A later `ollama pull` of the tag undoes it until setup.sh
  # runs again.
  # Captured first: `docker exec … | grep -q` fails under pipefail when grep stops early.
  emb_params="$(docker exec ollama ollama show --parameters "${SLM_EMBED_MODEL}" 2>/dev/null || true)"
  if ! grep -Eq '^num_ctx +4096$' <<<"${emb_params}"; then
    echo "   fitting ${SLM_EMBED_MODEL}: 4,096-token context…"
    unload "${SLM_EMBED_MODEL}"
    docker exec ollama sh -c "printf 'FROM %s\nPARAMETER num_ctx 4096\n' '${SLM_EMBED_MODEL}' > /tmp/fit.mf && ollama create '${SLM_EMBED_MODEL}' -f /tmp/fit.mf" >/dev/null
  fi
  # On a card under 30 GB (a 20 GB RTX 4000 Ada, a 24 GB A10G) the chat model's vision projector (~1.3 GB of VRAM)
  # would push the embedder onto the CPU; Toolbelt sends it text only, so drop it. With the embedder fitted both take
  # ~19 GB, 100% on the GPU. Re-runs skip a model already fitted.
  VRAM_MIB="$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -dc '0-9')"
  if [ -n "${VRAM_MIB}" ] && [ "${VRAM_MIB}" -lt 30000 ]; then
    chat_info="$(docker exec ollama ollama show "${SLM_CHAT_MODEL}" 2>/dev/null || true)"
    if grep -q '^  Projector' <<<"${chat_info}"; then
      echo "   fitting ${SLM_CHAT_MODEL} to this GPU (${VRAM_MIB} MiB): text only, without the vision projector (a minute or two)…"
      unload "${SLM_CHAT_MODEL}"
      # The first FROM is the model's weights; the next one is the projector.
      docker exec ollama sh -c "ollama show --modelfile '${SLM_CHAT_MODEL}' | awk '/^FROM /{n++; if (n>1) next} {print}' > /tmp/fit.mf && ollama create '${SLM_CHAT_MODEL}' -f /tmp/fit.mf" >/dev/null
    fi
  fi

  # Warm-load both models onto the GPU now, pinned (keep_alive:-1), so the stack
  # comes up against warm models. The default chat model's first load reads ~18 GB into
  # VRAM and can take a few minutes on a busy first boot — better to pay it here, once,
  # with a progress line, than to have a user's first question hang.
  echo "   warming models on the GPU (first load of the chat model can take a few minutes)…"
  curl -fsS http://localhost:11434/api/chat \
    -d "{\"model\":\"${SLM_CHAT_MODEL}\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"stream\":false,\"keep_alive\":-1}" >/dev/null \
    && echo "     chat model loaded." || echo "     !! chat warm-up failed — check 'docker logs ollama'."
  curl -fsS http://localhost:11434/api/embeddings \
    -d "{\"model\":\"${SLM_EMBED_MODEL}\",\"prompt\":\"hi\",\"keep_alive\":-1}" >/dev/null \
    && echo "     embedding model loaded." || echo "     !! embed warm-up failed — check 'docker logs ollama'."
else
  # Models served elsewhere: don't start, pull or warm anything; just check
  # the endpoint answers and has the models named in .env.
  LLM="${LLM_BASE_URL:-http://${HOST_IP}:11434/v1}"
  EMB="${EMBED_BASE_URL:-$LLM}"
  echo "==> Models served by your server: ${LLM} (LOCAL_OLLAMA=false)"
  for pair in "${SLM_CHAT_MODEL}|${LLM}|${LLM_API_KEY:-}" "${SLM_EMBED_MODEL}|${EMB}|${EMBED_API_KEY:-${LLM_API_KEY:-}}"; do
    IFS='|' read -r m url key <<<"$pair"
    if ! list="$(curl -fsS --max-time 10 -H "Authorization: Bearer ${key}" "${url}/models")"; then
      echo "!! ${url}/models did not answer. Check the URL and key in .env, and that the server"
      echo "   listens on an address the containers reach (HOST_IP, not 127.0.0.1)."
    elif grep -qF "\"${m}\"" <<<"$list"; then
      echo "   model $m listed at ${url}."
    else
      echo "!! $m is not listed at ${url}/models; set SLM_CHAT_MODEL / SLM_EMBED_MODEL to the names it lists."
    fi
  done
fi

# --- Toolbelt's settings ------------------------------------------------------------------------------------------
# The server runs as uid 10001 and reads these read-only: they must be readable by it (as .env is by anyone who can
# run docker here).
mkdir -p secrets && chmod 755 secrets
if [ ! -s secrets/kinetica.json ]; then
  python3 -c 'import json,sys; print(json.dumps({"password": sys.argv[1]}))' "$KINETICA_PASSWORD" > secrets/kinetica.json
  chmod 644 secrets/kinetica.json
fi
if [ ! -f toolbelt.config.json ]; then
  LLM="$LLM_BASE_URL" EMB="$EMBED_BASE_URL" python3 - <<'PY'
import json, os
e = os.environ
c = {
  "install": "compose",
  "plugins": ["@toolbelt/engine-postgres", "@toolbelt/engine-kinetica"],
  "disabled": [],
  # Files in KiFS, Kinetica's file system, under the folder "toolbelt", through the Kinetica connection below.
  "filestore": {"use": "@toolbelt/engine-kinetica", "config": {"root": "toolbelt", "connection": "kinetica"}},
  "services": {"server": "http://server:8080", "mcp": "http://mcp:8000"},
  "publicUrl": f"http://{e['HOST_IP']}:{e.get('TOOLBELT_PORT', '3080')}",
  "mcpPublicUrl": f"http://{e['HOST_IP']}:{e.get('TOOLBELT_MCP_PORT', '3100')}/mcp",
  "preflight": {"strict": True},
  "auth": {"admins": [e.get("TOOLBELT_ADMIN_USER") or "admin"]},
  "connections": {"kinetica": {"engine": "engine-kinetica", "settings": {"url": e["KINETICA_URL"], "user": e.get("KINETICA_USER") or "admin"},
    "secretFile": "/etc/toolbelt/secrets/kinetica.json", "defaultFor": ["tables", "documents", "vectors", "graph"]}},
  "model": {"use": "@toolbelt/model-openai", "config": {"baseUrl": e["LLM"], "model": e["SLM_CHAT_MODEL"]}},
  "embedder": {"use": "@toolbelt/embedder-openai", "config": {"baseUrl": e["EMB"], "model": e["SLM_EMBED_MODEL"], **({"dimension": int(e["SLM_EMBED_DIM"])} if e.get("SLM_EMBED_DIM") else {})}},
}
json.dump(c, open("toolbelt.config.json", "w"), indent=2)
PY
  chmod 644 toolbelt.config.json
fi
# Kinetica logins (optional): with KINETICA_HANDSHAKE_KEY in .env, people sign in with their Kinetica username and
# password and their queries run as their own Kinetica user. Synced from .env on every run, so adding or removing the
# key and running setup.sh again is all it takes; the server restarts when this changes.
signin_changed="$(KEY="${KINETICA_HANDSHAKE_KEY:-}" python3 - <<'PY'
import json, os
e = os.environ; key = e["KEY"].strip()
sec = json.load(open("secrets/kinetica.json")); c = json.load(open("toolbelt.config.json"))
sin = json.load(open("secrets/signin.json")) if os.path.exists("secrets/signin.json") else {}
before = json.dumps([sec, c, sin], sort_keys=True)
conn = c["connections"]["kinetica"]["settings"]
if key:
    sec["handshakeKey"] = key
    conn["actAs"] = e.get("KINETICA_USER") or "admin"
    sin = {"handshakeKey": key} # the sign-in plugin reads only its own secret settings, so it gets a file of its own
    c["signin"] = {"use": "@toolbelt/signin-kinetica", "config": {"url": e["KINETICA_URL"], "secretFile": "/etc/toolbelt/secrets/signin.json"}}
else:
    sec.pop("handshakeKey", None); conn.pop("actAs", None); c.pop("signin", None); sin = {}
if json.dumps([sec, c, sin], sort_keys=True) != before:
    json.dump(sec, open("secrets/kinetica.json", "w")); json.dump(c, open("toolbelt.config.json", "w"), indent=2)
    if sin: json.dump(sin, open("secrets/signin.json", "w"))
    elif os.path.exists("secrets/signin.json"): os.remove("secrets/signin.json")
    print("yes")
PY
)"
[ -f secrets/signin.json ] && chmod 644 secrets/signin.json
if [ -n "${KINETICA_HANDSHAKE_KEY:-}" ]; then echo "   sign-in: Kinetica logins (handshake key set)"; else echo "   sign-in: Toolbelt accounts"; fi
# server.env: the licence key (licence.key beside this file) and a model key other than Ollama's placeholder.
{
  [ -s licence.key ] && echo "TOOLBELT_LICENSE_KEY=$(tr -d ' \r\n' < licence.key)"
  key="${TOOLBELT_MODEL_API_KEY:-${LLM_API_KEY:-}}"
  [ -n "$key" ] && [ "$key" != ollama ] && echo "TOOLBELT_MODEL_API_KEY=${key}"
  true
} > server.env
chmod 600 server.env

# --- Start --------------------------------------------------------------------------------------------------------
# The extractor's model (~1.9 GB): from the offline bundle, or fetched once on the first online start. Once it is in
# its volume, the extractor never contacts the internet again.
vol="${COMPOSE_PROJECT_NAME:-toolbelt}_extractor-models"
helper="ghcr.io/toolbeltai/toolbelt-postgres:${TOOLBELT_VERSION}"
if docker volume inspect "$vol" >/dev/null 2>&1 && docker image inspect "$helper" >/dev/null 2>&1 \
   && docker run --rm --entrypoint sh -v "$vol":/m "$helper" -c 'ls /m/hub/models--*/snapshots/*/ >/dev/null 2>&1'; then
  [ "${TOOLBELT_OFFLINE:-0}" = 1 ] || { sed -i 's/^TOOLBELT_OFFLINE=.*/TOOLBELT_OFFLINE=1/' .env; export TOOLBELT_OFFLINE=1; }
  echo "   the extractor's model is on this PC: it starts offline"
else
  echo "   the extractor fetches its model (~1.9 GB) on its first start; this needs the internet once"
fi

say "Starting Toolbelt ${TOOLBELT_VERSION} (images already on this PC are used as they are)"
docker compose up -d --pull missing
[ -n "$signin_changed" ] && [ -n "$(docker compose ps -q server)" ] && docker compose up -d --force-recreate --no-deps server >/dev/null
printf '   waiting for the server'
for _ in $(seq 1 120); do
  [ "$(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q server)" 2>/dev/null)" = healthy ] && break; printf .; sleep 5
done; echo
[ "$(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q server)" 2>/dev/null)" = healthy ] \
  || { docker compose logs --tail 30 server; die "the server didn't start: its log above says why (docker compose logs server)"; }

S="http://127.0.0.1:${TOOLBELT_PORT:-3080}"
# The first admin account (only when the install has none; later runs leave accounts alone).
code="$(curl -s -o /tmp/tb-signup.$$ -w '%{http_code}' -H 'content-type: application/json' -H "origin: http://${HOST_IP}:${TOOLBELT_PORT:-3080}" \
  -d "$(python3 -c 'import json,os; e=os.environ; print(json.dumps({"name": e.get("TOOLBELT_ADMIN_USER") or "admin", "username": e.get("TOOLBELT_ADMIN_USER") or "admin", "email": e["TOOLBELT_ADMIN_EMAIL"], "password": e["TOOLBELT_ADMIN_PASSWORD"]}))')" \
  "$S/api/auth/sign-up/email" || true)"
if [ "$code" = 200 ]; then echo "   created the admin account ${TOOLBELT_ADMIN_USER:-admin}"; fi
rm -f /tmp/tb-signup.$$

echo
say "Up: http://${HOST_IP}:${TOOLBELT_PORT:-3080}  (sign in as ${TOOLBELT_ADMIN_USER:-admin})"
echo "    Agents: http://${HOST_IP}:${TOOLBELT_MCP_PORT:-3100}/mcp with a token from the console (Connect)"
echo "    The parser and the extractor load their models on first use. Next: ./smoke.sh"
