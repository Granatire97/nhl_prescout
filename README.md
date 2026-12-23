# NHL Pre-Scout

An opponent pre-scout tool for NHL coaches and GMs, built on the public NHL API. The pipeline pulls a team's season of play-by-play, boxscores, and shift charts, models it into team and player tendencies, and publishes a pre-scout report to a React front end with a Coach/GM toggle. Development is focused on the Detroit Red Wings, with team and season as config inputs so the same pipeline runs for any club.

## Tech stack

| Layer         | Choice                                                            |
| ------------- | ----------------------------------------------------------------- |
| Source        | NHL public API (play-by-play, boxscores, shift charts) + NHL EDGE |
| Ingestion     | Python (HTTP client), raw JSON cached to disk                     |
| Warehouse     | DuckDB                                                            |
| Transforms    | dbt v2 (built-in DuckDB adapter)                                  |
| Orchestration | Dagster (runs ingestion assets and dbt models)                    |
| Front end     | React + TypeScript, reads the pre-scout JSON contract             |
| Design        | Figma                                                             |
| Hosting       | Render static site                                                |

## Project structure

```text
config/      team and season settings
data/        raw JSON, manifest, and DuckDB warehouse (gitignored)
pipeline/    Dagster assets: ingestion, metrics, reporting
analytics/   dbt project: sources and staging models
app/         React front end
tests/       Unit tests (mocked, no live API calls)
```

## Setup

Requires Python 3.13, Node, and pnpm.

```bash
git clone https://github.com/Granatire97/nhl_prescout.git
cd nhl_prescout
python3.13 -m venv .venv
source .venv/bin/activate
pip install -e .
```

Front end:

```bash
cd app
pnpm install
```

## Configuration

Set the teams and season in `config/settings.yaml`:

    teams: ALL        # or a list, e.g. [DET, TOR]
    season: 20262027  # one season per run

- `teams: ALL` gets the season's teams from the NHL standings endpoint and fetches every team's schedule. The game list for pbp, boxscore and shifts is the deduplicated union of completed regular-season games across all schedule files in `data/raw/{season}/`, so each game is fetched once.
- To backfill another season, change `season`, run **Materialize all**, then set it back.
- The game list is built from every `schedule_*.json` in the season folder. To go back to a single team, delete the other schedule files first.

### Backfill and run times (Nov 2026, local Mac)

| Run                                 | Games  | Total time                          |
| ----------------------------------- | ------ | ----------------------------------- |
| 2025-26 full league backfill        | 1,312  | ~10.5 min                           |
| 2026-27 to date                     | 330    | ~3.5 min                            |
| Normal run, nothing new to download | ~1,640 | ~1.5 min (`raw_tables` 5s, dbt 23s) |

Disk size of `data/raw`: 1.2 GB (2025-26 full season plus 2026-27 to date, Nov 16, 2026).

## How to run

Pipeline (opens the Dagster UI at http://localhost:3000):

```bash
dagster dev
```

### Materialize the ingestion assets

1. Run `dagster dev` from the project root and open http://localhost:3000.
2. Go to **Assets** → **View lineage**.
3. Click **Materialize all**.

This runs five assets in order:

| Asset              | Output                                                                                                     |
| ------------------ | ---------------------------------------------------------------------------------------------------------- |
| `raw_schedule`     | `data/raw/{season}/schedule_{team}.json`, one file per team                                                |
| `raw_pbp`          | `data/raw/{season}/{gameId}/pbp.json` for every completed regular season game                              |
| `raw_boxscore`     | `data/raw/{season}/{gameId}/boxscore.json` for every completed regular season game                         |
| `raw_shifts`       | `data/raw/{season}/{gameId}/shifts.json` for every completed regular season game                           |
| `ingest_manifest`  | `ingest.manifest_latest` and `ingest.manifest_games` in `data/pre_scout_warehouse.duckdb`                  |
| `raw_tables`       | `raw.schedule`, `raw.pbp_plays`, `raw.boxscore_players`, `raw.shifts` in `data/pre_scout_warehouse.duckdb` |
| `stg_play_by_play` | `staging.stg_play_by_play` (dbt model, built by `dbt build`)                                               |

### Data quality flags

Each asset validates its files and records flagged game IDs in the run metadata. Flagged files are kept, not deleted.

| Flag                   | Asset          | Rule                                                                                                          |
| ---------------------- | -------------- | ------------------------------------------------------------------------------------------------------------- |
| `EMPTY_PLAYS`          | `raw_pbp`      | `plays` missing or empty                                                                                      |
| `MISSING_PLAYER_STATS` | `raw_boxscore` | either team has no forwards in `playerByGameStats`                                                            |
| `EMPTY_SHIFTS`         | `raw_shifts`   | no shift rows (`typeCode` 517)                                                                                |
| `PARTIAL_SHIFTS`       | `raw_shifts`   | either team has fewer than 18 players with shifts                                                             |
| `TRUNCATED_SHIFTS`     | `raw_shifts`   | shifts end before the game's last period, or a regulation game's last shift ends before 19:00                 |
| `OVERLAPPED_SHIFTS`    | `raw_shifts`   | a player has two shifts in the same period that overlap by more than 10 seconds (`MAX_SHIFT_OVERLAP_SECONDS`) |

Shootouts count as period 5 but have no shifts, so shift data is expected to end at period 4. Games with any flag are marked unusable in `ingest.manifest_games` and are not loaded to raw.

Known gaps:

- 2025-26: 1 unusable game (`2025020634`, overlapping goalie shifts).
- 2026-27: 51 `EMPTY_SHIFTS` games, mostly Oct 22–28, 2026 (missing at the NHL source, still empty when fetched Nov 16), and 2 `OVERLAPPED_SHIFTS`.

Flagged files are skipped on later runs like any cached file. Use `force: true` to re-fetch them (SCRUM-56 will automate retries).

`raw_pbp`, `raw_boxscore`, and `raw_shifts` skip games already on disk, so re-runs only fetch new games. Files are keyed by season and game ID, so games shared between teams are fetched once. Each run logs attempted, downloaded, skipped, failed, and flagged counts as asset metadata.

### Ingestion manifest

Every cache run appends one row per game to `data/manifest/{endpoint}.jsonl` (pbp, boxscore, shifts), so run history is never overwritten. Each row has the run ID, run timestamp, season, game ID, endpoint, status (`DOWNLOADED`, `SKIPPED`, `FAILED`), file size, and quality flags. Skipped games are re-validated, so their flags stay current.

`ingest_manifest` runs after all three cache assets and builds two DuckDB tables:

| Table                    | Grain           | Purpose                                                                                         |
| ------------------------ | --------------- | ----------------------------------------------------------------------------------------------- |
| `ingest.manifest_latest` | game + endpoint | Latest status for each file                                                                     |
| `ingest.manifest_games`  | game            | `usable = 1` only when pbp, boxscore, and shifts are all present, none failed, and none flagged |

Each run logs a summary: total games, complete games, unusable games, and counts per flag.

Unusable games and why:

```sql
SELECT game_id, all_flags
FROM ingest.manifest_games
WHERE usable = 0
ORDER BY game_id;
```

### Raw layer

`raw_tables` runs after `ingest_manifest` and loads the cached JSON into four DuckDB tables in the `raw` schema. Only games with `usable = 1` in `ingest.manifest_games` are loaded by default.

| Table                  | Grain                                                                    |
| ---------------------- | ------------------------------------------------------------------------ |
| `raw.schedule`         | one row per game on the team's schedule                                  |
| `raw.pbp_plays`        | one row per play-by-play event                                           |
| `raw.boxscore_players` | one row per player per game, labeled by `team_side` and `position_group` |
| `raw.shifts`           | one row per shift chart row                                              |

Every row has `game_id` and `loaded_at`. Nested fields are kept as JSON (`details` on plays, `stats` on players), and clock values like `toi` and `timeInPeriod` stay as `mm:ss` text. Type casting happens in dbt staging.

Each load runs in one transaction. A reload deletes the incoming games' rows before inserting, so re-runs replace data instead of duplicating it. Schedule rows are replaced by season and team. If any usable game has no rows in `raw.pbp_plays`, the run fails and rolls back.

To load unusable games too, set this in the launchpad:

```yaml
ops:
  raw_tables:
    config:
      include_unusable: true
```

### dbt

The dbt project lives in `analytics/` and runs on dbt v2, which includes the DuckDB adapter. The profile is in the repo (`analytics/profiles.yml`) and points at `data/pre_scout_warehouse.duckdb`. Set `DUCKDB_PATH` to use a different file.

Sources are the four `raw` tables. Staging models flatten them into typed columns. No team codes are hardcoded: team is always a column, so any team can be filtered with a `WHERE`.

| Model                      | Grain                                                | Tests                                                                                                   |
| -------------------------- | ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| `staging.stg_play_by_play` | one row per event (`event_key` = game ID + event ID) | `unique` and `not_null` on `event_key`, `not_null` on `game_id`, `home_team_abbrev`, `away_team_abbrev` |

Run dbt on its own:

```bash
cd analytics
dbt debug --profiles-dir .
dbt build --profiles-dir .
```

Run through Dagster: the dbt models show up as assets downstream of `raw_tables`. Materializing them runs `dbt build`, and each dbt test shows as an asset check.

![Dagster lineage](docs/dagster_lineage.png)

To re-download everything, open **Materialize → Open launchpad** and set:

```yaml
ops:
  raw_pbp:
    config:
      force: true
```

The same `force` config works for `raw_boxscore` and `raw_shifts`.

### Pre-scout report (JSON contract)

The report the app reads is a single JSON file built by `pipeline/reporting/generate_prescout.py`. It reads the warehouse, finds the team's next regular season game, and builds the report about that game's opponent.

Generate it from the repo root:

```bash
python -m pipeline.reporting.generate_prescout              # defaults to DET
python -m pipeline.reporting.generate_prescout --team BOS
```

Each run writes two files to `app/public/data/`:

| File                                           | Purpose                                        |
| ---------------------------------------------- | ---------------------------------------------- |
| `latest.json`                                  | What the app loads                             |
| `prescout_{TEAM}_{OPPONENT}_{YYYY-MM-DD}.json` | Archive copy, dated by the game's Eastern date |

Run the dbt models first. The generator opens the warehouse read-only, so stop any Dagster run that is writing to it. If the team's most recent game has not been loaded yet, the generator stops with "No upcoming game record found". Load the latest data and run it again.

**The contract.** The TypeScript types in `app/src/types/prescout.ts` are the source of truth. The JSON Schema used for validation is generated from them:

```bash
cd app
npx ts-json-schema-generator --path src/types/prescout.ts --type PrescoutData --out ../pipeline/reporting/prescout.schema.json
```

Every report is validated against `pipeline/reporting/prescout.schema.json` before it is written. A failed check stops the run and lists each problem by JSON path, so a broken report never reaches the app.

Every number in the report is a stat object:

```json
{ "value": ".875", "sampleSize": 345, "confidence": "high" }
```

`isEstimate: true` is added when the value is a projection, such as the goalie's start confidence. Confidence comes from the sample size:

| Sample        | High | Medium     | Low       |
| ------------- | ---- | ---------- | --------- |
| Games         | 10+  | 5 to 9     | 0 to 4    |
| Shots against | 300+ | 100 to 299 | under 100 |
| 5v5 minutes   | 300+ | 100 to 299 | under 100 |

**What is filled in today:**

| Section               | Status                                                                                     |
| --------------------- | ------------------------------------------------------------------------------------------ |
| `meta`                | Filled. `dataThroughDate` is the latest completed game across the league.                  |
| `coach.summary`       | Filled. `keys` and `videoChecks` are empty lists for now.                                  |
| `coach.specialTeams`  | Filled. `zoneTime` and `leagueZoneTime` are placeholders (`"n/a"`, sample 0, low).         |
| `coach.goalie`        | Filled. The goalie is whoever started the opponent's most recent game.                     |
| `coach.gameState`     | Filled. Shot rates are 5v5 only. `emptyNetPull` and `leagueEmptyNetPull` are placeholders. |
| `coach.faceoffs`      | `null`                                                                                     |
| `coach.playerTargets` | `null`                                                                                     |
| `gm.*` (all five)     | `null`                                                                                     |

A `null` section shows "Data not available yet" in the app. Placeholders keep the shape valid until the data behind them is built.

### Report archive

Every run writes two copies of the report:

- `app/public/data/latest.json`: the current report the app loads
- `app/public/data/archive/prescout_{TEAM}_{OPP}_{YYYY-MM-DD}.json`: a permanent copy (the date is the game day in Eastern time)

If a file for the same game already exists, the new one gets a version suffix (`_v2`, `_v3`, ...) instead of overwriting it.

`archive/index.json` lists every archived report, newest first. Each entry has the file name, game ID, game date, opponent (code, team ID, full name), home/away, schema version, generation time, and review status (`pending` by default).

To rebuild the index from the files in `archive/` (for example after adding or deleting reports by hand):

    ~/.venvs/py313/bin/python -m pipeline.reporting.generate_prescout --rebuild-index

### Nightly schedule

The whole pipeline runs on its own every night at **3:00 a.m. Eastern**:

1. Ingestion: schedules, play-by-play, boxscores and shifts for any new games, then the raw tables
2. dbt: every model and test
3. Report: `report_asset` builds the next pre-scout and writes `latest.json` plus the dated archive file

The report asset depends on the dbt models, so if ingestion or dbt fails, no report is written and the last good `latest.json` stays in place. A normal run takes about 3 minutes (Dec 2026, local Mac).

The job is `all_assets_job` and the schedule is `daily_job_schedule`, both defined in `pipeline/schedules.py`.

**Run it.** Schedules only fire while the Dagster daemon is running, so keep Dagster up and stop the Mac from sleeping:

```bash
caffeinate -i dagster dev
```

Keep the laptop plugged in with the lid open. `caffeinate` stops idle sleep only while Dagster is running.

**Check it.** In the Dagster UI, **Automation** shows the schedule and its last tick. Click `report_asset` to see the opponent, game date, file name and data-through date from the latest run.

**Run it now.** Open **Jobs → all_assets_job → Materialize all**.

**Change the team.** The report defaults to DET. To run it for another team, open the launchpad for `all_assets_job` and set:

```yaml
ops:
  report_asset:
    config:
      team: BOS
```

**Change the time.** Edit `cron_schedule` in `pipeline/schedules.py` (default `"0 3 * * *"`, timezone `America/New_York`). 3:00 a.m. leaves room for late west coast games, which end around 1:30 a.m. Eastern.

**Turn it off.** Toggle `daily_job_schedule` off under **Automation**. The schedule is defined with `default_status=RUNNING`, so it turns back on when Dagster restarts unless you change that.

## Hosting

The app is live at **https://nhl-prescout.vercel.app/**.

- **Host:** Vercel, connected to this GitHub repo. Root directory is `app/`, using the Vite preset. Every push to `main` triggers a redeploy (about a minute).
- **Data:** the app reads static JSON from `app/public/data/`. There is no backend.
- **Nightly publish:** after the 3 a.m. report run, the `publish_report` Dagster asset stages `app/public/data`. If anything changed, it commits `report: nightly` and pushes, and Vercel redeploys with the new report.
- **Past reports:** open any archived report with `?report=<file>`, for example `https://nhl-prescout.vercel.app/?report=prescout_DET_FLA_2026-12-12.json`. Unknown names fall back to the latest report.

**Known limitation:** the nightly run happens on a local machine, so `dagster dev` must be running at 3 a.m. (plugged in, lid open, ideally `caffeinate -i dagster dev`). If it isn't, the site keeps showing the last published report.

Data comes from the public NHL API. This is an independent project, not affiliated with or endorsed by the NHL or any team.

### Monitoring

dbt tests already run as Dagster asset checks (about 180 of them). Three more checks in `pipeline/checks.py` cover what dbt can't see, and a sensor posts to Discord when a run fails.

| Check             | Asset                              | Severity        | Fails when                                                                                                                                |
| ----------------- | ---------------------------------- | --------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `freshness_check` | `warehouse.fct_team_games`         | ERROR, blocking | The latest completed game in the schedule is more than 2 days newer than the latest game in the warehouse                                 |
| `shift_coverage`  | `ingest.manifest_games`            | WARN            | More than 10% of completed games in the last 7 days have usable play-by-play but no usable shifts (game ids listed in the check metadata) |
| `row_count`       | `warehouse.fct_team_game_strength` | ERROR           | Any played team-game does not have exactly 4 rows (ALL, 5v5, PP, PK)                                                                      |

`freshness_check` is blocking: if it fails, `report_asset` does not run, so a stale warehouse never produces a new report. The last good `latest.json` stays in place.

**Failure alerts.** `discord_alert` in `pipeline/sensors.py` runs whenever a run fails, including a failed blocking check, and posts the job name, run id and error to a Discord channel. It is on by default.

Set up the webhook once:

1. In Discord, open **Server Settings → Integrations → Webhooks → New Webhook**, choose a channel and copy the URL.
2. Add it to `~/.zshrc` (never to the repo):

   ```bash
   export ALERT_WEBHOOK_URL="https://discord.com/api/webhooks/..."
   ```

3. Run `source ~/.zshrc`, then start Dagster from that terminal.

If the variable is missing, the sensor logs a warning and sends nothing.

**Send a test alert.** Add `raise Exception("test alert")` as the first line inside `report_asset`, restart Dagster and run `all_assets_job`. A message should arrive within about 30 seconds. Remove the line afterwards.

### Front end

```bash
cd app
pnpm dev
```

## Run the tests

```bash
pip install -e ".[dev]"
pytest
```

### PDO (report time)

PDO = on-ice shooting % + on-ice save %, at 5v5. Around 100 is normal; above about 102 tends to regress. Not stored; computed from counts.

Team:

    SELECT team_abbrev, season,
           round(100.0 * sum(goals_for) / sum(shots_for)
               + 100.0 * (1 - sum(goals_against) / sum(shots_against)), 1) AS pdo_5v5
    FROM warehouse.fct_team_game_strength
    WHERE strength_bucket = '5v5'
    GROUP BY team_abbrev, season;

Player (games with shifts only):

    SELECT player_id, team_abbrev, season,
           round(100.0 * sum(goals_for_5v5) / sum(shots_for_5v5)
               + 100.0 * (1 - sum(goals_against_5v5) / sum(shots_against_5v5)), 1) AS pdo_5v5
    FROM warehouse.fct_player_games
    WHERE has_shifts
    GROUP BY player_id, team_abbrev, season;

Slot attempt share (5v5):

    SELECT team_abbrev, season,
           round(100.0 * sum(slot_corsi_for) / (sum(slot_corsi_for) + sum(slot_corsi_against)), 1) AS slot_share_5v5
    FROM warehouse.fct_team_game_strength
    WHERE strength_bucket = '5v5'
    GROUP BY team_abbrev, season;

## Project tracking

Work is tracked on the [Jira board](https://mgnhlprescout.atlassian.net/jira/software/projects/SCRUM/boards/1).
