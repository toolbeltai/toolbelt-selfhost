# Toolbelt light (0.2, previous release) — CPU box, hosted models

> **New install? Use [light-0.3](../light-0.3/)**: the current release, Toolbelt 0.3. This folder runs Toolbelt 0.2
> and is kept for existing installs.

Toolbelt on any CPU box, **no GPU**. The chat and embedding models are hosted
(Toolbelt-hosted inference, or any OpenAI-compatible endpoint); everything else runs
on your box. This is the fastest way to stand Toolbelt up next to a Kinetica proof of
concept: one command, no GPU drivers, no model downloads. It can bring its own
Kinetica or use one you already run.

## What runs where

**On the box:** atlas (UI + API), mcp (agent endpoint), auth, Postgres, Kinetica
(CPU build, unless you use your own), document parsing (docling), chunking
(smart-parser), and knowledge-graph extraction (GLiNER-relex on CPU, ~1–2 s per
document).

**Hosted:** the chat model and the embedding model, called directly over HTTPS with
your API key (`Authorization: Bearer`). The key lives only in `.env` (mode 600) and
in the containers that call the models.

**What leaves the box:** model calls only: questions, the context retrieved to answer
them, and document chunks being embedded. Your tables, files, parsed documents and
knowledge graph stay on the box. The hosted inference doesn't store requests.

## Install

```sh
git clone https://github.com/toolbeltai/toolbelt-selfhost
cd toolbelt-selfhost/light
./setup.sh               # first run writes .env and stops: put your key in it
#   INFERENCE_API_KEY=<your key>
./setup.sh               # checks the models with your key, brings it up
./smoke.sh               # proves it end to end
```

Then open `http://<HOST_IP>:3080` (admin / Admin123! with the bundled Kinetica).

`setup.sh` stops before starting anything if the key is missing or the endpoint
doesn't answer, and checks that `EMBED_DIM` matches what the embedding model returns.

## Models

| | Default | Setting |
|---|---|---|
| Endpoint | `https://inference.toolbelt.ai/v1` | `INFERENCE_BASE_URL` |
| API key | — | `INFERENCE_API_KEY` |
| Chat | `chat` (Gemma 4 26B) | `CHAT_MODEL` |
| Embeddings | `embeddings` (Qwen3-Embedding-4B), 2560 dimensions | `EMBED_MODEL`, `EMBED_DIM` |

Any OpenAI-compatible endpoint that takes a bearer key works: set the URL, key and
model names. The models are written into atlas on first start; to change them later,
use the Models page in the UI (or start from a fresh `cp-db` volume).

## Versions and upgrading

`TB_TAG` in `.env` pins the Toolbelt release: a `vX.Y.Z` tag of the images at
`ghcr.io/toolbeltai/toolbelt` (the default is the one in `.env.example`).
`setup.sh` never rewrites an existing `.env`, so `git pull` alone does not move you
to a new release. To upgrade:

```sh
git pull                              # newer compose file and scripts
sed -i 's/^TB_TAG=.*/TB_TAG=vX.Y.Z/' .env   # the release you want
./setup.sh                            # pulls it, runs the database migrations, restarts
```

Your data (the `cp-db-data` and `kinetica-persist` volumes) is kept. Control-plane
migrations run on start; there is no separate step.

## Use an existing Kinetica

Toolbelt talks to Kinetica as a trusted front end: Kinetica must have external
authentication on, with a handshake key Toolbelt also knows. In your Kinetica's
`gpudb.conf` (`[gaia]` section), then restart Kinetica:

```ini
enable_external_authentication = true
external_authentication_handshake_key = <encrypted handshake>   # gpudb_encrypt.sh "<handshake>"
unified_security_namespace = true
auto_create_external_users = true
```

Then in `.env`:

```sh
COMPOSE_PROFILES=                      # empty: don't start the bundled Kinetica
KINETICA_URL=http://<host>:9191        # as the containers reach it
TB_HANDSHAKE=<handshake>               # the plaintext you encrypted above
KINETICA_ADMIN_USER=admin              # the UI login: a Kinetica user and its password
KINETICA_ADMIN_PASSWORD='<password>'
```

`setup.sh` checks the admin login and the handshake against `KINETICA_URL` before
starting anything. If Kinetica runs on this box with host networking, the containers
reach it at the box's LAN IP (`http://<HOST_IP>:9191`); a host firewall must allow
that, or use host networking below.

## Host networking

Some boxes only work with host networking. On AWS, an instance-metadata hop limit of
1 means containers on a Docker bridge can't get the instance role's credentials (S3
loads fail). In `.env`:

```sh
COMPOSE_FILE=docker-compose.yml:host-network.yml
KINETICA_URL=http://127.0.0.1:9191     # bundled, or your existing Kinetica
```

Every service then uses the host's network; they reach each other on 127.0.0.1. Host
ports: atlas 3080, mcp 3100, auth 8380, smart-parser 3200, docling 5001, relex 8090,
Postgres 5433 (127.0.0.1 only), plus Kinetica's own when bundled. These must be free.

## Requirements

Docker with Compose v2.24 or later, `curl`, `openssl`, `python3`. Outbound HTTPS to
the model endpoint, to the image registries (ghcr.io, docker.io, quay.io), and to
huggingface.co (the knowledge-graph encoder downloads its ~1.8 GB model on first
start and keeps it in the `relex-models` volume). Disk: ~40 GB free to start (about
31 GB of images, the encoder model, and your data), plus room for the new images
when you upgrade. RAM: 32 GB minimum (Kinetica + docling + relex), more for larger
data; less with an existing Kinetica. Keep the folder on a local disk: Docker
can't bind-mount the scripts from a root-squashed NFS home directory.
x86_64; on ARM everything works except the knowledge-graph encoder (relex has no ARM
image yet).

## Files

| File | Purpose |
|---|---|
| `docker-compose.yml` | The stack. |
| `host-network.yml` | Host-networking override (see above). |
| `setup.sh` | Generates `.env`, checks the models (and an existing Kinetica), brings it up. |
| `smoke.sh` | Acceptance test, non-zero exit on failure. |
| `kinetica-init.sh` | Bundled Kinetica first-boot config (external auth + admin). |
| `start_auth.sh` | OIDC provider entry point. |
| `.env.example` | Config template. `TB_TAG` pins the release (see above). |

## Status

Proven end to end on 2026-11-18 with v0.2.94 (upgrade to v0.2.95 proven the same day on x86-gpu) on a 12-vCPU, 32 GB x86 VM with no GPU,
bundled Kinetica, Toolbelt-hosted models: a fresh install passes `smoke.sh` 26/26, and
an upgrade from v0.2.77 keeps namespaces, tables, documents, the knowledge graph and
vectors, then passes 26/26. Host networking is untested on AWS.
