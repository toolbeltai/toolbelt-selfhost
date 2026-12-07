# Toolbelt 0.3 on your workstation, with your Kinetica (offline)

Toolbelt runs on one PC with Docker: the web console and API, the agent (MCP) endpoint, document parsing, the
knowledge-graph extractor and the language models (Ollama on the NVIDIA GPU). Your data stays in your Kinetica.
Nothing is fetched from the internet while it runs.

You need:

- Windows 11 with WSL2 (Ubuntu 24.04) and Docker Engine 25 or later inside Ubuntu, with the NVIDIA Container Toolkit
  (as for the earlier install), or a Linux PC with the same
- an NVIDIA GPU with 20 GB or more (the models fit an RTX 4000 Ada 20 GB)
- 32 GB RAM or more, and about 80 GB free disk in Ubuntu's home folder (the bundle is about 30 GB; delete it after
  step 2 to get that back)
- a fixed IPv4 address for the PC that stays when the network is unplugged
- your Kinetica's address, and a Kinetica username and password for Toolbelt (admin, or a user allowed to create
  users, schemas and KiFS folders)
- this folder copied to the PC, and the offline bundle (`toolbelt-offline-x86-gpu-0.3`) unless the PC can reach the
  internet while you install

Nothing in your Kinetica's configuration changes, and it isn't restarted.

**Coming from 0.2: signing in is different.** People now sign in with Toolbelt accounts: `admin` with the password
from `.env`, and others you invite in Admin → Users; a Kinetica login no longer signs anyone in. Your Kinetica username
and password go in `.env` once (`KINETICA_USER`, `KINETICA_PASSWORD`, the one you used with 0.2 if it may create users
and schemas), and Toolbelt uses them to reach Kinetica. Existing tables don't appear by themselves: register them in a
workspace (console, `./register-tables.sh`, or `toolbelt_register_table`).

## 1. Remove the earlier Toolbelt (0.2)

Skip this on a PC that never had it. In the old `toolbelt-selfhost/x86-gpu` folder:

```sh
cd ~/toolbelt-selfhost/x86-gpu
docker compose down -v            # stops and removes Toolbelt 0.2 and its own data (its database, its bundled Kinetica)
docker rm -f ollama               # the models stay in the "ollama" volume and are used again
```

If your Kinetica is the one this folder started (the container `tb-kinetica`), leave out `-v`: it deletes that
Kinetica's data. Your own Kinetica is not touched. If 0.2 used it, 0.2's data is still in it; remove it only if you want it gone:

- one schema per Toolbelt account, `toolbelt_user_<name>`, holding its uploaded tables, document passages, vectors and
  graphs: `DROP SCHEMA toolbelt_user_<name> CASCADE`
- uploaded files, in each account's KiFS home directory (`~<name>`), one folder per workspace id: delete them in
  Kinetica's Workbench file browser, or `DROP DIRECTORY '~<name>/<folder>' WITH OPTIONS ('recursive' = 'true')`

Tables of yours that 0.2 only registered are untouched either way. If 0.2 had an account named `admin`, drop
`toolbelt_user_admin` before installing 0.3: the new admin account uses a schema of that name.

## 2. Load the bundle (once)

If this PC can reach the internet while you install, skip this step: `setup.sh` downloads the images and models once
(about 30 GB), and after that nothing is fetched. Put the track fusion example in `~/track-fusion-demo` yourself (step 6).

```sh
cd ~/toolbelt-selfhost
lib/offline-load.sh ~/toolbelt-offline-x86-gpu-0.3
```

It checks the files, loads the images and puts the models in place. About 10 minutes.

## 3. Settings

```sh
cd ~/toolbelt-selfhost/x86-gpu-0.3
cp .env.example .env
nano .env
```

Set these and save:

| Setting | What |
|---|---|
| `KINETICA_URL` | your Kinetica, e.g. `http://192.0.2.10:9191` (the PC's address if it runs on this PC; not `localhost`) |
| `KINETICA_USER`, `KINETICA_PASSWORD` | the Kinetica login Toolbelt uses |
| `TOOLBELT_ADMIN_PASSWORD` | the password of Toolbelt's first admin account (`admin`) |
| `HOST_IP` | the PC's fixed address (blank: the first address of the PC) |

If you have a Toolbelt licence key, save it as `licence.key` in this folder (or paste it later in Admin → Licence).

## 4. Install and start

```sh
./setup.sh
./smoke.sh
```

`setup.sh` checks it can sign in to Kinetica, starts Ollama on the GPU with both models fitted to the card, and starts
Toolbelt. `smoke.sh` checks everything end to end: services, sign-in, Health, a table in Kinetica registered and asked
about over MCP, a PDF read and searched, and the knowledge graph. Each line says `ok` or `FAIL` with the reason.

## 5. Use it

- Open `http://<HOST_IP>:3080` and sign in as `admin` with the password from `.env` (not a Kinetica login; that changed
  from 0.2). Invite people in Admin → Users.
- Agents connect to `http://<HOST_IP>:3100/mcp` (or a workspace's own `/ns/<workspace id>/mcp`) with a token
  from the console (Connect).
- Admin → Health shows every part; Admin → Licence shows the licence key.

## 6. Try the track fusion example

Five synthetic sensors (radar, RF, EO/IR camera, Remote ID, ADS-B) watching one airfield, fused in Kinetica with plain
SQL, then asked about in Toolbelt. The bundle put it in `~/track-fusion-demo` (without the bundle: `git clone
https://github.com/toolbeltai/track-fusion-demo ~/track-fusion-demo`, and `pip install numpy` instead of `PYTHONPATH=.pylib`).

```sh
cd ~/track-fusion-demo
export KINETICA_URL=http://192.0.2.10:9191 KINETICA_USER=admin KINETICA_PASSWORD='...'   # as in .env
PYTHONPATH=.pylib python3 generate.py          # 30 minutes of sensor data, about 77,500 rows
python3 load.py                                # schema track_fusion: tables, views, fusion, alerts (about a minute)
python3 run_sql.py experiments/refresh_all.sql # wait for the fused views before trusting answers
python3 run_sql.py sql/08_questions.sql        # the five questions answered in SQL, to check Toolbelt against
```

Make the fused views part of a workspace:

```sh
cd ~/toolbelt-selfhost/x86-gpu-0.3
./register-tables.sh "Track fusion" track_fusion.track_identity track_fusion.fused_blind \
  track_fusion.alert_zone_events track_fusion.alert_signal_loss track_fusion.alert_anomalous_flight \
  track_fusion.zones track_fusion.sensors
```

(An agent can do the same over the workspace's MCP address: `toolbelt_register_table` with `{"table": "track_fusion.fused_blind"}`,
once per view. Admin → Public assets is for catalog entries; it doesn't add a table to a workspace.)

Then tell the workspace the example's conventions: open the workspace "Track fusion" in the console, Overview → Add
Metadata → Custom, name it "Track fusion conventions" and paste `~/track-fusion-demo/toolbelt/workspace-context.txt`.
Without it the model reads "the last 10 minutes" against the wall clock (the data is a recorded run) and has to guess
where the airfield is.

Ask in the workspace's chat, or from an agent over the workspace's MCP address with `toolbelt_ask` (both work; the
chat shows each step, `toolbelt_ask` returns the answer and its SQL in one call):

1. Which tracks were seen by 3 or more sensors in the last 10 minutes?
2. Which tracks entered a restricted or no-fly zone, and when?
3. Which drones that aren't authorised came within 3 km of the airfield?
4. What was the closest any drone came to a manned aircraft?
5. Which drone stopped broadcasting Remote ID, and did radar keep tracking it?

Each answer shows the SQL it ran; the expected answers are in the "Ask about it with Toolbelt" section of
`~/track-fusion-demo/README.md`, and `sql/08_questions.sql` computes them. With gemma4:26b on Ollama the chat answered
all five correctly (25 s to under 2 minutes each), and `toolbelt_ask` did too (17 to 41 s each) with the model's
thinking off, which Toolbelt asks Ollama for since 0.3.39. This repository's `examples/register_and_ask.py` asks
over MCP.

To fuse your live ADS-B feed alongside the synthetic sensors, follow "Use your real ADS-B feed" in
`~/track-fusion-demo/README.md`.

## What Toolbelt keeps in your Kinetica

Signed in as `KINETICA_USER`, Toolbelt creates:

- a schema per account, `toolbelt_user_<name>`, for the tables people upload and document passages with their vectors
- a Kinetica user per account (`tbu_<name>`) and per workspace (`tbns_<id>`), each with a KiFS home directory, so each
  account and workspace reaches only its own data
- the KiFS directory `toolbelt` for uploaded files

Tables you already have are only read, once you register them in a workspace. To remove everything Toolbelt made:
drop them (`DROP SCHEMA toolbelt_user_<name> CASCADE`, `DROP USER tbu_<name>` and `DROP USER tbns_<id>`, which also
remove their home directories, and `DROP DIRECTORY 'toolbelt' WITH OPTIONS ('recursive' = 'true')`).

Toolbelt's own records (accounts, workspaces, settings) are in a Postgres database on this PC (the `toolbelt_data`
Docker volume). Back it up with `docker compose --profile backup run --rm backup`.

## How people get to your existing schemas and tables

Toolbelt signs in to Kinetica as `KINETICA_USER`, and gives each Toolbelt account and each workspace its own Kinetica
user (above). Tables and views you already have reach Toolbelt when you register them in a workspace: in the console,
with `./register-tables.sh`, or with `toolbelt_register_table` over the workspace's MCP address. They are read in
place; nothing is copied. Registering checks that the account doing it can read the table in Kinetica (if it can't,
Toolbelt says so: grant that account's Kinetica user read on it), then grants the workspace's Kinetica user read on
it. Who can use a workspace, and so its tables, is set by sharing the workspace in Toolbelt.

## Restarting the PC

Everything starts again on its own. Before restarting Windows, run `sudo systemctl stop docker` in Ubuntu. Don't use
`docker compose stop` for this: containers you stop yourself stay stopped (`docker compose start` brings them back).

## If something fails

| Symptom | Fix |
|---|---|
| `setup.sh`: Kinetica refused the password, or didn't answer | check `KINETICA_URL`, `KINETICA_USER`, `KINETICA_PASSWORD` in `.env` |
| `setup.sh`: containers can't reach the GPU | install the NVIDIA Container Toolkit, then `sudo nvidia-ctk runtime configure --runtime=docker && sudo systemctl restart docker` |
| A `smoke.sh` line fails | `docker compose logs <service>` says why; `./setup.sh` is safe to run again |
| Sign-in page refuses after a network change | the PC's address must stay the `HOST_IP` in `.env` |
