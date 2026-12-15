# Toolbelt 0.3 light: any CPU box, hosted models

Installs Toolbelt 0.3.44, the current release.

Toolbelt on one machine with Docker and no GPU: the web console and API, the agent (MCP) endpoint, document parsing,
the knowledge-graph extractor and a Postgres 18 database (pgvector + PostGIS) for your data. The chat and embedding
models are hosted: Toolbelt-hosted inference, or any OpenAI-compatible endpoint. The quickest way to try Toolbelt
or run a proof of concept.

You need:

- Docker Engine 25 or later with Docker Compose 2.24 or later, plus `curl` and `python3`
- 8 GB of memory for Docker and about 10 GB of free disk (about 4 GB of images, 1.9 GB for the extractor's model, and
  your data)
- outbound HTTPS to the model endpoint, ghcr.io, and huggingface.co (the extractor downloads its model once, on its
  first start)
- an API key for the model endpoint

The images are x86 (amd64). On an ARM machine such as a Mac with Apple silicon, `setup.sh` has Docker run them
emulated: slower, but fine for a trial.

## What runs where

**On the box:** the server (console, API, sign-in), the MCP server, Postgres, the parser (the lite one: text PDFs,
Office files, Tesseract OCR) and the extractor (entities and relations for the knowledge graph, on the CPU).

**Hosted:** the chat model and the embedding model. Only model calls leave the box: questions, the context retrieved to
answer them, and document passages being embedded. Your tables, files and graph stay on the box, or in your Kinetica
if you use one (below).

## Install

```sh
git clone https://github.com/toolbeltai/toolbelt-selfhost
cd toolbelt-selfhost/light-0.3
cp .env.example .env
nano .env        # set TOOLBELT_ADMIN_PASSWORD and TOOLBELT_MODEL_API_KEY
./setup.sh
./smoke.sh
```

`setup.sh` makes sure the chat model answers and the embedding model returns vectors with your key (it writes their
length into `.env`), then starts Toolbelt and creates the admin account. It stops with the reason if something is missing.
`smoke.sh` checks everything end to end, with an `ok` or `FAIL` line for each check: the services, sign-in, Health, a CSV
uploaded and queried with SQL, the same table queried and asked about over MCP with a token, a PDF read and searched,
and the knowledge graph extracted from it. It leaves a workspace called "Smoke test", which you can delete in the console.

Then open `http://<HOST_IP>:3080` and sign in as `admin` with the password from `.env`. Invite people in Admin → Users.
Agents connect to `http://<HOST_IP>:3100/mcp` with a token from the console (Connect).

`HOST_IP` is the address people type in the browser; sign-in refuses pages opened at any other address. If it's blank,
`setup.sh` fills in this machine's first address. Use `localhost` when the browser runs on the same machine.

## Models

| | Default | Setting in `.env` |
|---|---|---|
| Endpoint | `https://inference.toolbelt.ai/v1` | `TOOLBELT_MODEL_URL` |
| API key | (none) | `TOOLBELT_MODEL_API_KEY` |
| Chat | `chat` | `TOOLBELT_CHAT_MODEL` |
| Embeddings | `embeddings` | `TOOLBELT_EMBED_MODEL` (`TOOLBELT_EMBED_DIM` is filled in by `setup.sh`) |

Any OpenAI-compatible endpoint (`.../v1`) that takes `Authorization: Bearer <key>` works: set the URL, the key and the
model names, then run `./setup.sh` again. A model server on this machine is `http://host.docker.internal:<port>/v1`.
Changing the embedding model on an install that already holds documents means embedding them again.

No hosted endpoint? `--profile models` in `docker-compose.yml` runs small models on the CPU with Ollama. See the notes
at the top of that file.

## Your Kinetica (optional)

By default your data lives in the bundled Postgres. To keep tables, documents, vectors and graphs in a Kinetica you run,
with files in its KiFS, set these in `.env` and run `./setup.sh` again:

```sh
KINETICA_URL=http://<kinetica-host>:9191   # an address the containers reach; not localhost
KINETICA_USER=admin                        # may create users, schemas and directories
KINETICA_PASSWORD=<password>
```

`setup.sh` checks that it can sign in before it starts anything. Toolbelt gives each account its own Kinetica user and
schema; nothing in Kinetica's configuration changes. Tables you already have are read in place once you register them
in a workspace (`toolbelt_register_table` over MCP, or in the console). The `x86-gpu-0.3` guide covers grants, the
Enterprise image (sign in with Kinetica logins, agent control) and what Toolbelt creates in Kinetica. Both folders use the same settings.

## Versions and updating

`.env` pins the release (`TOOLBELT_VERSION=0.3.44`). Toolbelt stays on that version until you change it. The
version in this folder's `.env.example` is the one tested here. To update:

```sh
docker compose --profile backup run --rm backup   # back up first: into the files volume, backups/<UTC time>/
git pull                                          # the newer compose file and scripts
nano .env                                         # TOOLBELT_VERSION=<new release>
./setup.sh                                        # pulls the images, keeps your data, updates the database
./smoke.sh
```

`setup.sh` never changes `TOOLBELT_VERSION`, so `git pull` on its own won't move you to a new release. An update can
change Toolbelt's database, and going back to an older version isn't tested: restore the backup instead (the commands
are at the backup service in `docker-compose.yml`). Releases and their notes:
[github.com/toolbeltai/toolbelt/releases](https://github.com/toolbeltai/toolbelt/releases).

`setup.sh` writes `toolbelt.config.json` (and `secrets/kinetica.json` when you use Kinetica) from `.env` on every
run. Change `.env`, not those files.

## Coming from light (0.2)

0.3 is a new install, not an upgrade in place: it has its own database and volumes (the `toolbelt-light-03` Compose
project), and people sign in with Toolbelt accounts. Both use ports 3080 and 3100, so stop or remove 0.2 first, or set
`TOOLBELT_PORT` and `TOOLBELT_MCP_PORT` in `.env`. To remove 0.2, run `docker compose down -v` in the old
`light` folder. That deletes 0.2's data, including its bundled Kinetica. If you want to keep that Kinetica, leave
out `-v`.

## Stopping, restarting, removing

The services are set to `restart: unless-stopped`, so Docker starts them again after a reboot. `docker compose stop` stops it until `docker compose start`.
`docker compose down` removes the containers and keeps your data. `docker compose down -v` deletes the data too,
including the secrets made on first start.

## If something fails

| Symptom | Fix |
|---|---|
| `setup.sh`: the endpoint refused the key, or a model didn't answer | check `TOOLBELT_MODEL_URL`, `TOOLBELT_MODEL_API_KEY` and the model names in `.env` |
| `setup.sh`: Kinetica refused the password, or didn't answer | check `KINETICA_URL`, `KINETICA_USER`, `KINETICA_PASSWORD` |
| `smoke.sh`: `wait  extractor still starting` | its first start downloads its model (1.9 GB); run `./smoke.sh` again in a few minutes |
| A `smoke.sh` line fails | `docker compose logs <service>` says why; `./setup.sh` is safe to run again |
| On an ARM machine the console stops answering and `docker compose ps` shows the server `unhealthy` | the emulated server stopped responding once in our tests on a Mac; `docker compose restart server mcp` brings it back |
| The sign-in page refuses | open Toolbelt at `http://<HOST_IP>:3080` exactly; change `HOST_IP` in `.env` and run `./setup.sh` |
