import json
import duckdb
from pathlib import Path
from typing import Any
from datetime import UTC, datetime, timezone
from pipeline.endpoints import DB_PATH, SCHEMA_PATH, REPORT_JSON, GAME_JSON
from jsonschema import Draft7Validator
from zoneinfo import ZoneInfo


def build_meta(con: duckdb.DuckDBPyConnection, team_abbrev: str) -> dict:
        result = con.execute(
            """
                WITH last_game AS (
                    SELECT 
                        *,
                        LAG(game_date) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_game,
                        LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision,
                        LAG(game_date) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS data_through
                    FROM warehouse.fct_team_games
                    WHERE game_type = 2
                )
                SELECT
                    lg.game_id,
                    strftime(lg.game_date, '%Y-%m-%d') AS game_date,
                    strftime(s.start_time_utc, '%Y-%m-%dT%H:%M:%SZ') AS start_time_utc,
                    lg.team_abbrev,
                    lg.opponent,
                    CASE 
                        WHEN lg.is_home THEN 'home'
                        ELSE 'away'
                    END AS homeAway,
                    strftime(lg.last_game, '%Y-%m-%d') AS last_game,
                    lg.last_decision,
                    strftime(lg.data_through, '%Y-%m-%d') AS data_through
                FROM last_game lg
                JOIN staging.stg_schedule s
                ON lg.game_id = s.game_id
                WHERE team_abbrev = ?
                    AND lg.decision IS NULL 
                    AND lg.last_decision IS NOT NULL
                    AND lg.game_date >= current_date
            """,
            [team_abbrev.upper()]
        )
        row = result.fetchone()

        if not row:
            raise ValueError(f"No upcoming game record found for team: {team_abbrev}")

        columns = [desc[0] for desc in result.description]
        meta = dict(zip(columns, row))
        result = {}
        result["schemaVersion"] = "1.0.0"
        result['team'] = team_abbrev.upper()
        result['opponent'] = meta['opponent']
        result['gameDate'] = meta['start_time_utc']
        result['homeAway'] = meta['homeAway']
        result['dataThroughDate'] = meta['data_through']
        result["generatedAt"] = datetime.now(timezone.utc).isoformat()

        return result

# Section Functions
def coach_faceoffs(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def coach_gameState(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def coach_goalie(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def coach_playerTargets(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def coach_specialTeams(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def coach_summary(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def gm_headToHead(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def gm_players(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def gm_rosterChanges(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def gm_standings(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def gm_summary(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

# Assemble into your final JSON structure
def build_report(db_path: str | Path, team_abbrev: str) -> dict[str, Any]:
    # Open one shared read-only connection for meta and all 11 sections
    with duckdb.connect(str(db_path), read_only=True) as con:
        meta = build_meta(con, team_abbrev)
        coach_info = {
            "summary": coach_summary,
            "specialTeams": coach_specialTeams,
            "faceoffs": coach_faceoffs,
            "playerTargets": coach_playerTargets,
            "goalie": coach_goalie,
            "gameState": coach_gameState
        }
        gm_info = {
            "summary": gm_summary,
            "players": gm_players,
            "rosterChanges": gm_rosterChanges,
            "headToHead": gm_headToHead,
            "standings": gm_standings
        }
        coach = {key: builder(con, meta) for key, builder in coach_info.items()}
        gm = {key: builder(con, meta) for key, builder in gm_info.items()}

    return {
        "meta": meta,
        "coach": coach,
        "gm": gm,
    }

def validation(report: dict):
    schema = json.loads(Path(SCHEMA_PATH).read_text())
    validator = Draft7Validator(schema)

    errors = sorted(validator.iter_errors(report), key=lambda e: e.json_path)
    if errors:
        details = "\n".join(f"{e.json_path}: {e.message}" for e in errors)
        raise ValueError(f"Pre-scout JSON failed schema validation:\n{details}")

if __name__ == "__main__":
    # Assemble final JSON structure
    reports = build_report(DB_PATH, "DET")
    validation(reports)

    latest_path = Path(REPORT_JSON)
    meta = reports["meta"]
    game_day = datetime.fromisoformat(meta["gameDate"]).astimezone(ZoneInfo("America/New_York")).date()
    game_path_file = f"prescout_{meta['team']}_{meta['opponent']}_{game_day}.json"
    game_path = GAME_JSON / game_path_file


    latest_path.parent.mkdir(parents=True, exist_ok=True)
    with latest_path.open("w", encoding="utf-8") as f:
        json.dump(reports, f, indent=4)

    with game_path.open("w", encoding="utf-8") as f:
        json.dump(reports, f, indent=4)

    print(json.dumps(reports, indent=2))