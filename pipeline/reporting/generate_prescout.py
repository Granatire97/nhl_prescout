import json
import duckdb
from pathlib import Path
from typing import Any
from datetime import datetime, timezone
from pipeline.endpoints import DB_PATH, SCHEMA_PATH, REPORT_JSON, ARCHIVE_DIR
from jsonschema import Draft7Validator
from zoneinfo import ZoneInfo
import argparse

def get_versioned_path(filepath: Path) -> Path:
    if not filepath.exists():
        return filepath

    version = 2
    while True:
        new_name = f"{filepath.stem}_v{version}{filepath.suffix}"
        candidate = filepath.with_name(new_name)
        
        if not candidate.exists():
            return candidate
            
        version += 1

def rebuild_index():
    index_path = ARCHIVE_DIR / "index.json"
    entries = []

    with duckdb.connect(str(DB_PATH), read_only=True) as con:
        for path in ARCHIVE_DIR.glob("prescout_*.json"):
            report = json.loads(path.read_text(encoding="utf-8"))
            meta = report["meta"]
            index = build_index(con, team_abbrev=meta["team"], start_date=meta["gameDate"], opponent=meta["opponent"], meta=meta, filename=path.name)

            entries.append(index)
        entries.sort(key=lambda e: e["generatedAt"], reverse=True)

    with index_path.open("w", encoding="utf-8") as f:
        json.dump(entries, f, indent=4)



def stat_builder(value: Any, sampleSize: int, confidence: str, isEstimate: bool = False) -> dict:
    if isEstimate == False: 
        dict_1 = {"value": value, "sampleSize": sampleSize, "confidence": confidence}
        return dict_1
    else: 
        dict_2 = {"value": value, "sampleSize": sampleSize, "confidence": confidence, "isEstimate": True}
        return dict_2

def confidence_builder(games: int) -> str:
    if games >= 10:
        return 'high'
    elif games >= 5:
        return 'medium'
    else:
        return 'low'

def confidence_builder_goalie(shots: int) -> str:
    if shots >= 300:
        return 'high'
    elif shots >= 100:
        return 'medium'
    else:
        return 'low'

def confidence_builder_shot_rates(minutes: int) -> str:
    if minutes >= 300:
        return 'high'
    elif minutes >= 100:
        return 'medium'
    else:
        return 'low'
    
def ordinal(n: int) -> str: 
    if n is None: 
        return ""
    
    val = abs(n)

    if 11 <= (val % 100) <= 13:
        suffix = "th"
    else:
        suffixes = {1: "st", 2: "nd", 3: "rd"}
        suffix = suffixes.get(val % 10, "th")

    return f"{n}{suffix}"

def seconds_to_mmss(s: int | float) -> str:
    mins, secs = divmod(int(s), 60)
    return f"{mins}:{secs:02d}" 

def pick_lines(groups: dict, unit_type: str, how_many: int, max_shared: int) -> list:
    accepted = []
    rank = 1
    while (unit_type, rank) in groups and len(accepted) < how_many:
        candidate = groups[(unit_type, rank)]
        names = {p["name"] for p in candidate}

        too_similar = False
        for line in accepted:
            shared = names & {p["name"] for p in line}
            if len(shared) >= max_shared:
                too_similar = True

        if not too_similar:
            accepted.append(candidate)
        rank += 1
    return accepted

def calc_sv_pct(shots, goals):
    if not shots:
        return "n/a"  # or 0.0, depending on what stat_builder expects
    return f"{round((shots - goals) / shots, 3):.3f}".lstrip("0")

def build_index(con: duckdb.DuckDBPyConnection, team_abbrev: str, start_date: datetime, opponent:str, meta: dict[str, Any], filename: str) -> dict:
    result = con.execute("""
                            SELECT
                                game_id,
                                game_date,
                                home_team_abbrev,
                                home_team_place_name, 
                                home_team_common_name,
                                away_team_abbrev,
                                away_team_place_name,
                                away_team_common_name,
                                home_team_id,
                                away_team_id
                            FROM staging.stg_schedule
                            WHERE strftime(start_time_utc, '%Y-%m-%dT%H:%M:%SZ') = ?
                            AND ((home_team_abbrev = ? AND away_team_abbrev = ?)
                                OR (away_team_abbrev = ? AND home_team_abbrev = ?))
                            """,
                            [start_date, team_abbrev.upper(), opponent.upper(), team_abbrev.upper(), opponent.upper()]
                        )
    row = result.fetchone()

    if not row:
        raise ValueError(f"No upcoming game record found for team: {team_abbrev}")
    
    columns = [desc[0] for desc in result.description]
    index = dict(zip(columns, row))

    result = {}
    result["file"] = filename
    result["gameId"] = index["game_id"]
    result['gameDate'] = meta['gameDate']
    if meta["homeAway"] == 'home':
        result['opponent'] = {"code": index["away_team_abbrev"], "teamId": index["away_team_id"], "name": f"{index['away_team_place_name']} {index['away_team_common_name']}"}
    else: 
        result['opponent'] = {"code": index["home_team_abbrev"], "teamId": index["home_team_id"], "name": f"{index['home_team_place_name']} {index['home_team_common_name']}"}
    result['homeAway'] = meta['homeAway']
    result['schemaVersion'] = meta['schemaVersion']
    result["generatedAt"] = meta["generatedAt"]
    result["reviewStatus"] = "pending"

    return result




def build_meta(con: duckdb.DuckDBPyConnection, team_abbrev: str) -> dict:
        result = con.execute(
            """
                WITH last_game AS (
                    SELECT 
                        *,
                        LAG(game_date) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_game,
                        LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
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
                    lg.last_decision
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

        data_through = con.execute(
            """
            SELECT 
                strftime(max(game_date), '%Y-%m-%d') AS data_through
            FROM warehouse.fct_team_games 
            WHERE decision IS NOT NULL AND game_type = 2
            """
        )
        data_through_row = data_through.fetchone()

        if not data_through_row:
            raise ValueError(f"No team games found")

        data_through_columns = [desc[0] for desc in data_through.description]
        dataThrough = dict(zip(data_through_columns, data_through_row))

        result = {}
        result["schemaVersion"] = "1.0.0"
        result['team'] = team_abbrev.upper()
        result['opponent'] = meta['opponent']
        result['gameDate'] = meta['start_time_utc']
        result['homeAway'] = meta['homeAway']
        result['dataThroughDate'] = dataThrough['data_through']
        result["generatedAt"] = datetime.now(timezone.utc).isoformat()

        return result

# Section Functions
def coach_faceoffs(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def coach_gameState(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    shot_rates = con.execute(
    """
    WITH last_game AS (
        SELECT 
            *,
            LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
        FROM warehouse.fct_team_games
        WHERE game_type = 2
    ),
    next_game_info AS (
        SELECT
            lg.season,
            lg.game_id,
            lg.team_abbrev,
            lg.opponent,
        FROM last_game lg
        WHERE team_abbrev = ?
            AND lg.decision IS NULL 
            AND lg.last_decision IS NOT NULL
            AND lg.game_date >= current_date
    ),
    next_game_details AS (
        SELECT 
            t.team_abbrev AS team_abbrev,
            t.rest_days AS restDays,
            t.is_back_to_back AS backToBack,
            g.season AS season
        FROM last_game t
        JOIN next_game_info g
            ON g.game_id = t.game_id 
            AND g.opponent = t.team_abbrev
    ),
    team_events AS (
        SELECT 
            d.team_abbrev,
            e.*
        FROM next_game_details d 
        JOIN warehouse.fct_team_games t 
            ON d.team_abbrev = t.team_abbrev
            AND t.season = d.season
            AND t.game_type = 2
        JOIN warehouse.fct_events e 
            ON e.game_id = t.game_id
        WHERE e.period_type <> 'SO'
    ),
    game_scores AS (
        SELECT
            t.*,
            SUM(CASE WHEN t.event_team_abbrev = t.home_team_abbrev AND t.type_desc_key = 'goal' THEN 1 ELSE 0 END) OVER (
            PARTITION BY t.game_id
            ORDER BY t.sort_order
            ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
            ) AS home_score,
            SUM(CASE WHEN t.event_team_abbrev = t.away_team_abbrev AND t.type_desc_key = 'goal' THEN 1 ELSE 0 END) OVER (
            PARTITION BY t.game_id
            ORDER BY t.sort_order
            ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
            ) AS away_score
        FROM team_events t
    ),
    duration AS (
        SELECT 
            *,
            coalesce(LEAD(event_game_seconds) OVER (PARTITION BY game_id ORDER BY sort_order) - event_game_seconds, 0) AS duration
        FROM game_scores
    ),
    score_state AS (
        SELECT 
            *,
            CASE 
                WHEN home_score = away_score THEN 'Tied' 
                WHEN team_abbrev = home_team_abbrev AND home_score < away_score THEN 'Trailing'
                WHEN team_abbrev = home_team_abbrev AND home_score > away_score THEN 'Leading'
                WHEN team_abbrev = away_team_abbrev AND home_score < away_score THEN 'Leading'
                WHEN team_abbrev = away_team_abbrev AND home_score > away_score THEN 'Trailing'
            END AS state
        FROM duration 
    ),
    calcs AS (
        SELECT 
            e.state,
            COUNT(*) FILTER (WHERE (e.event_team_abbrev = e.team_abbrev AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_for,
            COUNT(*) FILTER (WHERE (e.event_team_abbrev <> e.team_abbrev AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_against,
            SUM(e.duration)::BIGINT AS seconds
        FROM score_state e
        WHERE skater_state = '5v5'
        GROUP BY state
    )
    SELECT 
        state,
        (seconds / 60)::INTEGER AS minutes, 
        corsi_for, 
        corsi_against,
        ROUND((corsi_for * 3600) / seconds, 1) AS for_per_60,
        ROUND((corsi_against * 3600) / seconds, 1) AS against_per_60
    FROM calcs
    ORDER BY CASE state WHEN 'Leading' THEN 1 WHEN 'Tied' THEN 2 ELSE 3 END
    """, [meta["team"]]
    )

    shot_rates_cols = [desc[0] for desc in shot_rates.description]
    shot_rates_rows = [dict(zip(shot_rates_cols, row)) for row in shot_rates.fetchall()]

    if not shot_rates_rows:
        raise ValueError(f"No shot rate data found for team: {meta['opponent']}")

    shot_rates_stats = []
    for row in shot_rates_rows:
        if row["minutes"] is None: continue
        state = {
            "state": row["state"],
            "for": stat_builder(row["for_per_60"], row["minutes"], confidence_builder_shot_rates(row["minutes"])),
            "against": stat_builder(row["against_per_60"], row["minutes"], confidence_builder_shot_rates(row["minutes"])),
        }
        shot_rates_stats.append(state)

    goals_per_period = con.execute(
        """
        WITH last_game AS (
        SELECT 
            *,
            LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
        FROM warehouse.fct_team_games
        WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent,
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM last_game t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        team_events AS (
            SELECT 
                d.team_abbrev,
                e.*
            FROM next_game_details d 
            JOIN warehouse.fct_team_games t 
                ON d.team_abbrev = t.team_abbrev
                AND t.season = d.season
                AND t.game_type = 2
            JOIN warehouse.fct_events e 
                ON e.game_id = t.game_id
            WHERE e.period_type <> 'SO'
        )
        SELECT 
            period, 
            COUNT(*) FILTER (WHERE event_team_abbrev = team_abbrev AND type_desc_key = 'goal') AS goals_for,
            COUNT(*) FILTER (WHERE event_team_abbrev <> team_abbrev AND type_desc_key = 'goal') AS goals_against,
            COUNT(DISTINCT game_id) AS games_played
        FROM team_events
        WHERE period <= 3
        GROUP BY period 
        ORDER BY period 
        """, [meta["team"]]
    )

    goals_per_period_cols = [desc[0] for desc in goals_per_period.description]
    goals_per_period_rows = [dict(zip(goals_per_period_cols, row)) for row in goals_per_period.fetchall()]

    if not goals_per_period_rows:
        raise ValueError(f"No goals by period data found for team: {meta['opponent']}")

    goals_per_period_stats = []
    for row in goals_per_period_rows:
        if row["period"] is None: continue
        period = {
            "period": ordinal(row["period"]),
            "for": stat_builder(row["goals_for"], row["games_played"], confidence_builder(row["games_played"])),
            "against": stat_builder(row["goals_against"], row["games_played"], confidence_builder(row["games_played"])),
        }
        goals_per_period_stats.append(period)

    gameState = {}
    gameState["shotRates"] = shot_rates_stats
    gameState["goalsByPeriod"] = goals_per_period_stats
    gameState["emptyNetPull"] = stat_builder("n/a", 0, "low")
    gameState["leagueEmptyNetPull"] = stat_builder("n/a", 0, "low")
    gameState["videoChecks"] = []
    return gameState

def coach_goalie(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    goalie_results = con.execute(
        """
        WITH last_game AS (
            SELECT 
                *,
                LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
            FROM warehouse.fct_team_games
            WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent,
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM last_game t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        last_game_played AS (
            SELECT
                g.game_id,
                d.team_abbrev,
                d.season,
                d.backToBack,
            FROM next_game_details d
            JOIN warehouse.fct_team_games g
                ON d.season = g.season
                AND d.team_abbrev = g.team_abbrev
            WHERE g.decision IS NOT NULL
            QUALIFY ROW_NUMBER() OVER (ORDER BY g.game_date DESC) = 1
        ),
        starter AS (
            SELECT
                l.season,
                g.player_id
            FROM last_game_played l
            JOIN warehouse.fct_goalie_games g
                ON l.game_id = g.game_id
                AND l.team_abbrev = g.team_abbrev
            WHERE g.is_starter
        ),
        player_info AS (
            SELECT 
                g.player_id,
                s.season,
                SUM(g.shots_against_under20) AS shots_against_under20, 
                SUM(g.shots_against_20to40) AS shots_against_20to40, 
                SUM(g.shots_against_40plus) AS shots_against_40plus, 
                SUM(g.goals_against_under20) AS goals_against_under20, 
                SUM(g.goals_against_20to40) AS goals_against_20to40,
                SUM(g.goals_against_40plus) AS goals_against_40plus,
                SUM(g.shots_against_tip_ins) AS shots_against_tip_ins,
                SUM(g.goals_against_tip_ins) AS goals_against_tip_ins,
                SUM(g.shots_against_deflected) AS shots_against_deflected,
                SUM(g.goals_against_deflected) AS goals_against_deflected,
                SUM(g.shots_against_backhand) AS shots_against_backhand,
                SUM(g.goals_against_backhand) AS goals_against_backhand,
                SUM(g.shots_against_slap) AS shots_against_slap,
                SUM(g.goals_against_slap) AS goals_against_slap,
                SUM(g.shots_against_wrist) AS shots_against_wrist,
                SUM(g.goals_against_wrist) AS goals_against_wrist,
                SUM(g.shots_against_snap) AS shots_against_snap,
                SUM(g.goals_against_snap) AS goals_against_snap,
                SUM(g.shots_against_other) AS shots_against_other,
                SUM(g.goals_against_other) AS goals_against_other
            FROM starter s
            JOIN warehouse.fct_goalie_games g 
                ON s.player_id = g.player_id
                AND g.season = s.season
            GROUP BY ALL
        ),
        player_name AS (
            SELECT 
                i.*,
                n.player_name,
            FROM player_info i
            LEFT JOIN warehouse.dim_players n
            ON i.player_id = n.player_id
            AND i.season = n.season
        )
        SELECT *
        FROM player_name
        """, [meta["team"]]
    )
    goalie_result_row = goalie_results.fetchone()

    if not goalie_result_row:
        raise ValueError(f"No upcoming game record found for team: {meta['team']}")

    goalie_result_columns = [desc[0] for desc in goalie_results.description]
    goalie_results_record = dict(zip(goalie_result_columns, goalie_result_row))

    per_game_results = con.execute(
        """
        WITH last_game AS (
            SELECT 
                *,
                LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
            FROM warehouse.fct_team_games
            WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent,
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM last_game t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        last_game_played AS (
            SELECT
                g.game_id,
                d.team_abbrev,
                d.season,
                d.backToBack,
            FROM next_game_details d
            JOIN warehouse.fct_team_games g
                ON d.season = g.season
                AND d.team_abbrev = g.team_abbrev
            WHERE g.decision IS NOT NULL
            QUALIFY ROW_NUMBER() OVER (ORDER BY g.game_date DESC) = 1
        ),
        starter AS (
            SELECT
                l.season,
                g.player_id
            FROM last_game_played l
            JOIN warehouse.fct_goalie_games g
                ON l.game_id = g.game_id
                AND l.team_abbrev = g.team_abbrev
            WHERE g.is_starter
        ),
        last_ten AS (
            SELECT
                b.team_abbrev,
                b.player_id AS player_id,
                b.shots_against,
                b.goals_against,
                b.game_date
            FROM starter a 
            JOIN warehouse.fct_goalie_games b 
                ON a.player_id = b.player_id
                AND a.season = b.season
            WHERE b.player_id IS NOT NULL 
            QUALIFY ROW_NUMBER() OVER (
                PARTITION BY b.player_id 
                ORDER BY b.game_date DESC
            ) <= 10
        )
        SELECT 
            game_date,
            ROUND((shots_against - goals_against) / NULLIF(shots_against, 0), 3) AS per_game_save_percentage
        FROM last_ten
        ORDER BY game_date
        """, [meta["team"]]
    )

    per_game_results_cols = [desc[0] for desc in per_game_results.description]

    per_game_rows = [dict(zip(per_game_results_cols, row)) for row in per_game_results.fetchall()]

    if not per_game_rows:
        raise ValueError(f"No recent goalie games found for team: {meta['opponent']}")

    game_stats = []
    for row in per_game_rows:
        if row["per_game_save_percentage"] is None: continue
        point = {
            "label": row["game_date"].strftime("%b %-d"),
            "value": float(row["per_game_save_percentage"]),
        }
        game_stats.append(point)

    goalie = {}
    goalie["name"] = goalie_results_record["player_name"]
    goalie["zones"] = [ 
                        {"label": "High Danger", "x": 50, "y": 50, "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_under20"], goalie_results_record["goals_against_under20"]), goalie_results_record["shots_against_under20"], confidence_builder_goalie(goalie_results_record["shots_against_under20"]))},
                        {"label": "Mid", "x": 28, "y": 28, "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_20to40"], goalie_results_record["goals_against_20to40"]), goalie_results_record["shots_against_20to40"], confidence_builder_goalie(goalie_results_record["shots_against_20to40"]))},
                        {"label": "Long", "x": 72, "y": 28, "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_40plus"], goalie_results_record["goals_against_40plus"]), goalie_results_record["shots_against_40plus"], confidence_builder_goalie(goalie_results_record["shots_against_40plus"]))}
                    ]
    goalie["lastTen"] = game_stats
    goalie["shotTypes"] =   [

                            {"type": "Wrist", "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_wrist"], goalie_results_record["goals_against_wrist"]), goalie_results_record["shots_against_wrist"],confidence_builder_goalie(goalie_results_record["shots_against_wrist"]))},
                            {"type": "Slap", "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_slap"], goalie_results_record["goals_against_slap"]), goalie_results_record["shots_against_slap"],confidence_builder_goalie(goalie_results_record["shots_against_slap"]))},
                            {"type": "Snap", "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_snap"], goalie_results_record["goals_against_snap"]), goalie_results_record["shots_against_snap"],confidence_builder_goalie(goalie_results_record["shots_against_snap"]))},
                            {"type": "Tip", "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_tip_ins"], goalie_results_record["goals_against_tip_ins"]), goalie_results_record["shots_against_tip_ins"],confidence_builder_goalie(goalie_results_record["shots_against_tip_ins"]))},
                            {"type": "Deflected", "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_deflected"], goalie_results_record["goals_against_deflected"]), goalie_results_record["shots_against_deflected"],confidence_builder_goalie(goalie_results_record["shots_against_deflected"]))},
                            {"type": "Backhand", "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_backhand"], goalie_results_record["goals_against_backhand"]), goalie_results_record["shots_against_backhand"],confidence_builder_goalie(goalie_results_record["shots_against_backhand"]))},
                            {"type": "Other", "stat": stat_builder(calc_sv_pct(goalie_results_record["shots_against_other"], goalie_results_record["goals_against_other"]), goalie_results_record["shots_against_other"],confidence_builder_goalie(goalie_results_record["shots_against_other"]))}

                            ]
    goalie["videoChecks"] = []

    return goalie

def coach_playerTargets(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    return None

def coach_specialTeams(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    pp_units = con.execute (
        """
        WITH last_game AS (
            SELECT 
                *,
                LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
            FROM warehouse.fct_team_games
            WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent,
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM last_game t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        last_10_game_played AS (
            SELECT
                g.game_id,
                d.team_abbrev,
                d.season,
                d.backToBack,
            FROM next_game_details d
            JOIN warehouse.fct_team_games g
                ON d.season = g.season
                AND d.team_abbrev = g.team_abbrev
            WHERE g.decision IS NOT NULL
            QUALIFY ROW_NUMBER() OVER (ORDER BY g.game_date DESC) <= 10
        ),
        group_units AS (
            SELECT 
                u.season,
                u.unit_type,
                u.unit_players,
                SUM(u.toi_seconds) AS total_toi
            FROM warehouse.fct_unit_games u
            JOIN last_10_game_played g
                ON u.game_id = g.game_id
                AND u.team_abbrev = g.team_abbrev
                AND u.season = g.season
            WHERE u.unit_type IN ('PP')
            GROUP BY u.unit_type, u.unit_players, u.season
        ),
        ranked_units AS (
            SELECT
                u.season,
                u.unit_type,
                u.unit_players,
                u.totaL_toi,
                ROW_NUMBER() OVER (PARTITION BY u.unit_type ORDER BY u.total_toi DESC) AS line_rank
            FROM group_units u
        ),
        top_units AS (
            SELECT
                *,
            FROM ranked_units
            WHERE (unit_type = 'PP' AND line_rank <= 6)
        ),
        player_unnest AS (
            SELECT
                t.*,
                unnest(t.unit_players) AS player_id
            FROM top_units t
        ),
        line_info AS (
            SELECT 
                u.unit_type,
                u.line_rank,
                p.player_name
            FROM player_unnest u
            JOIN warehouse.dim_players p
                ON u.player_id = p.player_id
                AND u.season = p.season
        )
        SELECT *
        FROM line_info
        ORDER BY line_rank
        """, [meta["team"]]
    )
    pp_units_cols = [desc[0] for desc in pp_units.description]

    pp_units_rows = [dict(zip(pp_units_cols, row)) for row in pp_units.fetchall()]

    if not pp_units_rows:
        raise ValueError(f"No PP unit info found for team: {meta['opponent']}")

    groups = {}
    for row in pp_units_rows:
        player = {
            "name": row["player_name"]
        }
        key = (row["unit_type"], row["line_rank"])
        groups.setdefault(key, []).append(player)

    powerPlayUnits = pick_lines(groups, "PP", 2, 3)

    shot_map = con.execute(
        """
        WITH last_game AS (
            SELECT 
                *,
                LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
            FROM warehouse.fct_team_games
            WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent,
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM last_game t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        shot_map AS (
        SELECT
            d.team_abbrev,
            d.season,
            e.x_norm, 
            e.y_norm, 
            e.shot_distance
        FROM next_game_details d 
        JOIN warehouse.fct_events e 
            ON e.event_team_abbrev = d.team_abbrev
        JOIN warehouse.fct_team_games g 
            ON e.game_id = g.game_id
            AND g.team_abbrev = d.team_abbrev
            AND g.season = d.season 
        WHERE e.strength_state = 'PP' 
            AND e.type_desc_key IN ('shot-on-goal', 'goal')
            AND g.game_type = 2
        ),
        danger_scale AS (
            SELECT 
                *,
                CASE 
                    WHEN shot_distance < 10 THEN 5
                    WHEN shot_distance >= 10 AND shot_distance < 20 THEN 4
                    WHEN shot_distance >= 20 AND shot_distance < 30 THEN 3
                    WHEN shot_distance >= 30 AND shot_distance < 40 THEN 2
                    ELSE 1
                END AS danger_scale
            FROM shot_map
        )
        SELECT *
        FROM danger_scale
        """, [meta["team"]]
    )

    shot_map_cols = [desc[0] for desc in shot_map.description]
    shot_map_rows = [dict(zip(shot_map_cols, row)) for row in shot_map.fetchall()]

    if not shot_map_rows:
        raise ValueError(f"No shot map found for team: {meta['opponent']}")

    shot_map_stats = []
    for row in shot_map_rows:
        if row["x_norm"] is None: continue
        point = {
            "x": float(row["x_norm"]),
            "y": float(row["y_norm"]),
            "danger": row["danger_scale"],
        }
        shot_map_stats.append(point)

    player_penalties = con.execute(
        """
        WITH last_game AS (
            SELECT 
                *,
                LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
            FROM warehouse.fct_team_games
            WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent,
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM last_game t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        penalties_player AS (
            SELECT 
                p.player_id,
                SUM(p.penalties_taken) AS taken,
                SUM(p.penalties_drawn) AS drawn
            FROM next_game_details n 
            JOIN warehouse.fct_team_games t
                ON n.team_abbrev = t.team_abbrev
                AND n.season = t.season
            JOIN warehouse.fct_player_penalties p 
                ON t.game_id = p.game_id
                AND p.team_abbrev = n.team_abbrev
            GROUP BY p.player_id
        ),
        top_period AS (
            SELECT 
                p.player_id,
                p.period,
                SUM(p.penalties_taken) AS taken,
            FROM next_game_details n 
            JOIN warehouse.fct_team_games t
                ON n.team_abbrev = t.team_abbrev
                AND n.season = t.season
            JOIN warehouse.fct_player_penalties p 
                ON t.game_id = p.game_id
                AND p.team_abbrev = n.team_abbrev
            GROUP BY p.player_id, p.period 
            QUALIFY ROW_NUMBER() OVER (PARTITION BY p.player_id ORDER BY taken DESC, period) = 1
        ),
        player_info AS (
            SELECT 
                g.season, 
                g.team_abbrev, 
                g.player_id,
                COUNT(*) AS games
            FROM warehouse.fct_player_games g 
            JOIN next_game_details d 
                ON d.season = g.season
                AND d.team_abbrev = g.team_abbrev
            GROUP BY ALL 
        )
        SELECT 
            d.player_name, 
            p.taken, 
            p.drawn, 
            i.games,
            t.period,
            t.taken AS period_taken
        FROM penalties_player p
        JOIN top_period t
            ON p.player_id = t.player_id 
        JOIN player_info i 
            ON i.player_id = p.player_id
        JOIN warehouse.dim_players d
            ON d.player_id = p.player_id 
            AND d.season = i.season
        ORDER BY p.taken DESC LIMIT 4
        
        """, [meta["team"]]
    )

    player_penalties_cols = [desc[0] for desc in player_penalties.description]
    player_penalties_rows = [dict(zip(player_penalties_cols, row)) for row in player_penalties.fetchall()]

    if not player_penalties_rows:
        raise ValueError(f"No penalties for players found for team: {meta['opponent']}")

    player_penalties_stats = []
    for row in player_penalties_rows:
        if row["player_name"] is None: continue
        player = {
            "player": row["player_name"],
            "taken": stat_builder(row["taken"], row["games"], confidence_builder(row["games"])),
            "drawn": stat_builder(row["drawn"], row["games"], confidence_builder(row["games"])),
            "period": stat_builder("OT" if row["period"] == 4 else ordinal(row["period"]), row["period_taken"], confidence_builder(row["period_taken"])),
        }
        player_penalties_stats.append(player)

    specialTeams = {}
    specialTeams["powerPlayUnits"] = [
        {"name": f"PP Unit {i + 1}", "players": [p["name"] for p in unit]}
        for i, unit in enumerate(powerPlayUnits)
    ]
    specialTeams["shotMap"] = shot_map_stats
    specialTeams["zoneTime"] = stat_builder("n/a", 0, "low")
    specialTeams["leagueZoneTime"] = stat_builder("n/a", 0, "low")
    specialTeams["penalties"] = player_penalties_stats
    specialTeams["videoChecks"] = []
    return specialTeams

def coach_summary(con: duckdb.DuckDBPyConnection, meta: dict[str, Any]) -> Any:
    results = con.execute(
        """
        WITH last_game AS (
            SELECT 
                *,
                LAG(game_date) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_game,
                LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision,
                LAG(game_date) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS data_through
            FROM warehouse.fct_team_games
            WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM warehouse.fct_team_games t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        team_results AS (
            SELECT
                a.season,
                a.team_abbrev,
                a.restDays,
                a.backToBack,
                COUNT(*) FILTER (WHERE b.decision = 'W') AS wins,
                COUNT(*) FILTER (WHERE b.decision = 'L') AS losses,
                COUNT(*) FILTER (WHERE b.decision = 'OTL') AS ot_losses,
            FROM next_game_details a 
            JOIN warehouse.fct_team_games b 
                ON a.team_abbrev = b.team_abbrev
                AND a.season = b.season
            GROUP BY ALL
        ),
        last_ten AS (
            SELECT
                b.team_abbrev AS opponent,
                b.decision AS decision,
            FROM next_game_details a 
            JOIN warehouse.fct_team_games b 
                ON a.team_abbrev = b.team_abbrev
                AND a.season = b.season
            WHERE b.decision IS NOT NULL 
            QUALIFY ROW_NUMBER() OVER (
                PARTITION BY b.team_abbrev 
                ORDER BY b.game_date DESC
            ) <= 10
        ),
        last_ten_record AS (
            SELECT 
                opponent,
                COUNT(*) FILTER (WHERE b.decision = 'W') AS wins,
                COUNT(*) FILTER (WHERE b.decision = 'L') AS losses,
                COUNT(*) FILTER (WHERE b.decision = 'OTL') AS ot_losses
            FROM last_ten b
            GROUP BY opponent
        )
        SELECT
            r.season,
            r.wins + r.losses + r.ot_losses AS sample_size,
            concat_ws('-', r.wins, r.losses, r.ot_losses) AS record,
            concat_ws('-', t.wins, t.losses, t.ot_losses) AS last_ten,
            restDays,
            backToBack
        FROM team_results r
        JOIN last_ten_record t
            ON r.team_abbrev = t.opponent
        """, [meta["team"]]
    )
    result_row = results.fetchone()

    if not result_row:
        raise ValueError(f"No upcoming game record found for team: {meta['team']}")

    result_columns = [desc[0] for desc in results.description]
    results_record = dict(zip(result_columns, result_row))

    pp_pk = con.execute(
        """
        WITH sums AS (
            SELECT 
                team_abbrev,
                season,
                SUM(pp_goals_for) AS total_pp_goals_for,
                SUM(pp_opportunities) AS total_pp_opportunities,
                SUM(times_shorthanded) AS total_shorthanded,
                SUM(pp_goals_against) AS total_pp_goals_against
            FROM warehouse.fct_team_special_teams
            GROUP BY ALL 
        )
        SELECT 
            season, 
            team_abbrev,
            ROUND((total_pp_goals_for / total_pp_opportunities) * 100, 2) AS pp_percentage,
            ROUND(((total_shorthanded - total_pp_goals_against) / total_shorthanded) * 100, 2) AS pk_percentage,
            RANK() OVER (PARTITION BY season ORDER BY pp_percentage DESC) AS pp_rank,
            RANK() OVER (PARTITION BY season ORDER BY pk_percentage DESC) AS pk_rank
        FROM sums
        WHERE season = ?
        QUALIFY team_abbrev = ?
        """, [results_record['season'], meta['opponent']]
    )
    pp_pk_row = pp_pk.fetchone()

    if not pp_pk_row:
        raise ValueError(f"No PP/PK info found for team: {meta['opponent']}")

    pp_pk_columns = [desc[0] for desc in pp_pk.description]
    pp_pk_record = dict(zip(pp_pk_columns, pp_pk_row))

    goalies = con.execute(
        """
        WITH last_game AS (
            SELECT 
                *,
                LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
            FROM warehouse.fct_team_games
            WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent,
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM last_game t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        last_game_played AS (
            SELECT
                g.game_id,
                d.team_abbrev,
                d.season,
                d.backToBack,
            FROM next_game_details d
            JOIN warehouse.fct_team_games g
                ON d.season = g.season
                AND d.team_abbrev = g.team_abbrev
            WHERE g.decision IS NOT NULL
            QUALIFY ROW_NUMBER() OVER (ORDER BY g.game_date DESC) = 1
        ),
        player_info AS (
            SELECT 
                g.player_id,
                gd.backToBack,
                gd.season
            FROM last_game_played gd
            JOIN warehouse.fct_goalie_games g 
                ON gd.game_id = g.game_id
                AND g.team_abbrev = gd.team_abbrev
            WHERE g.is_starter
        ),
        player_name AS (
            SELECT 
                i.player_id,
                n.player_name,
                i.season,
                i.backToBack
            FROM player_info i
            LEFT JOIN warehouse.dim_players n
            ON i.player_id = n.player_id
            AND i.season = n.season
        ),
        player_details AS (
            SELECT 
                n.player_id,
                n.player_name,
                SUM(g.shots_against) AS total_shots_against,
                SUM(g.goals_against) AS total_goals_against,
                COUNT(*) FILTER (WHERE g.is_starter) AS count_of_starts,
                n.backToBack
            FROM player_name n
            JOIN warehouse.fct_goalie_games g
                ON g.player_id = n.player_id 
                AND g.season = n.season
            GROUP BY ALL 
        ),
        last_ten AS (
            SELECT
                b.team_abbrev,
                b.player_id AS player_id,
                b.shots_against,
                b.goals_against
            FROM player_name a 
            JOIN warehouse.fct_goalie_games b 
                ON a.player_id = b.player_id
                AND a.season = b.season
            WHERE b.player_id IS NOT NULL 
            QUALIFY ROW_NUMBER() OVER (
                PARTITION BY b.player_id 
                ORDER BY b.game_date DESC
            ) <= 10
        ),
        last_ten_record AS (
            SELECT 
                player_id,
                SUM(g.shots_against) AS total_shots_against,
                SUM(g.goals_against) AS total_goals_against
            FROM last_ten g
            GROUP BY player_id
        )
        SELECT
            d.player_id,
            d.player_name, 
            d.count_of_starts,
            d.total_shots_against AS full_season_sample_size,
            ROUND(((d.total_shots_against - d.total_goals_against) / d.total_shots_against), 3) AS save_percentage,
            CASE 
                WHEN d.total_shots_against >= 300 THEN 'high'
                WHEN d.total_shots_against >= 100 AND d.total_shots_against < 300 THEN 'medium' 
                WHEN d.total_shots_against < 100 THEN 'low'
            END AS confidence,
            t.total_shots_against AS last_10_sample_size,
            ROUND(((t.total_shots_against - t.total_goals_against) / t.total_shots_against), 3) AS last_10_save_percentage,
            CASE 
                WHEN t.total_shots_against >= 300 THEN 'high'
                WHEN t.total_shots_against >= 100 AND t.total_shots_against < 300 THEN 'medium' 
                WHEN t.total_shots_against < 100 THEN 'low'
            END AS last_10_confidence,
            CASE
                WHEN d.backToBack OR d.count_of_starts < 15 THEN 'Uncertain'
                ELSE 'Likely'
            END AS startConfidence
        FROM player_details d
        JOIN last_ten_record t
        ON d.player_id = t.player_id 
        """, [meta['team']]
    )
    goalies_rows = goalies.fetchone()

    if not goalies_rows:
        raise ValueError(f"No goalie found for team: {meta['opponent']}")

    goalies_cols = [desc[0] for desc in goalies.description]
    goalies_record = dict(zip(goalies_cols, goalies_rows))

    line_pairs = con.execute(
        """
        WITH last_game AS (
        SELECT 
            *,
            LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
        FROM warehouse.fct_team_games
        WHERE game_type = 2
        ),
        next_game_info AS (
            SELECT
                lg.season,
                lg.game_id,
                lg.team_abbrev,
                lg.opponent,
            FROM last_game lg
            WHERE team_abbrev = ?
                AND lg.decision IS NULL 
                AND lg.last_decision IS NOT NULL
                AND lg.game_date >= current_date
        ),
        next_game_details AS (
            SELECT 
                t.team_abbrev AS team_abbrev,
                t.rest_days AS restDays,
                t.is_back_to_back AS backToBack,
                g.season AS season
            FROM last_game t
            JOIN next_game_info g
                ON g.game_id = t.game_id 
                AND g.opponent = t.team_abbrev
        ),
        last_10_game_played AS (
            SELECT
                g.game_id,
                d.team_abbrev,
                d.season,
                d.backToBack,
            FROM next_game_details d
            JOIN warehouse.fct_team_games g
                ON d.season = g.season
                AND d.team_abbrev = g.team_abbrev
            WHERE g.decision IS NOT NULL
            QUALIFY ROW_NUMBER() OVER (ORDER BY g.game_date DESC) <= 10
        ),
        group_units AS (
            SELECT 
                u.unit_type,
                u.unit_players,
                SUM(u.toi_seconds) AS total_toi
            FROM warehouse.fct_unit_games u
            JOIN last_10_game_played g
                ON u.game_id = g.game_id
                AND u.team_abbrev = g.team_abbrev
                AND u.season = g.season
            WHERE u.unit_type IN ('F3', 'D2')
            GROUP BY u.unit_type, u.unit_players
        ),
        ranked_units AS (
            SELECT
                u.unit_type,
                u.unit_players,
                u.totaL_toi,
                ROW_NUMBER() OVER (PARTITION BY u.unit_type ORDER BY u.total_toi DESC) AS line_rank
            FROM group_units u
        ),
        top_units AS (
            SELECT
                *,
            FROM ranked_units
            WHERE (unit_type = 'F3' AND line_rank <= 12)
                OR (unit_type = 'D2' AND line_rank <= 8)
        ),
        player_unnest AS (
            SELECT
                t.*,
                unnest(t.unit_players) AS player_id
            FROM top_units t
        ),
        player_info AS (
            SELECT 
                u.*,
                g.game_date,
                g.game_id,
                p.season,
                g.position,
                g.toi_all_seconds,
            FROM player_unnest u
            JOIN warehouse.fct_player_games g 
                ON u.player_id = g.player_id
            JOIN last_10_game_played p 
                ON p.game_id = g.game_id
                AND p.team_abbrev = g.team_abbrev
        ),
        toi_last_10 AS (
            SELECT  
                season,
                player_id,
                position,
                unit_type,
                line_rank,
                toi_all_seconds,
                ROW_NUMBER() OVER (PARTITION BY player_id, unit_type, line_rank ORDER BY game_date DESC, game_id DESC) AS game_number
            FROM player_info
        ),
        avg_toi AS (
            SELECT
                t.player_id,
                ANY_VALUE(t.position) AS position,
                ANY_VALUE(t.season) AS season,
                d.player_name,
                t.unit_type, 
                t.line_rank,
                COUNT(*) AS sampleSize,
                ROUND(AVG(t.toi_all_seconds)) AS overall_avg_toi,
                ROUND(AVG(t.toi_all_seconds) FILTER (WHERE t.game_number BETWEEN 1 AND 5), 2) AS avg_toi_last_5,
                ROUND(AVG(t.toi_all_seconds) FILTER (WHERE t.game_number BETWEEN 6 AND 10), 2) AS avg_toi_prev_5
            FROM toi_last_10 t
            JOIN warehouse.dim_players d
            ON t.player_id = d.player_id 
            AND t.season = d.season 
            WHERE t.game_number <= 10
            GROUP BY t.player_id, d.player_name, t.unit_type, t.line_rank
        )
        SELECT
            a.*,
            CASE 
                WHEN (a.avg_toi_last_5 - a.avg_toi_prev_5) >= 60 THEN 'up'
                WHEN (a.avg_toi_last_5 - a.avg_toi_prev_5 ) <= -60 THEN 'down'
                ELSE 'flat'
            END AS toi_trend
        FROM avg_toi a
        ORDER BY a.unit_type, a.line_rank
        """, [meta['team']]
    )
    line_pairs_cols = [desc[0] for desc in line_pairs.description]

    line_rows = [dict(zip(line_pairs_cols, row)) for row in line_pairs.fetchall()]

    if not line_rows:
        raise ValueError(f"No line info found for team: {meta['opponent']}")

    groups = {}
    for row in line_rows:
        player = {
            "name": row["player_name"],
            "position": row["position"],
            "toi": stat_builder(seconds_to_mmss(row["overall_avg_toi"]), row["sampleSize"], confidence_builder(row["sampleSize"])),
            "trend": stat_builder(row["toi_trend"], row["sampleSize"], confidence_builder(row["sampleSize"])),
        }
        key = (row["unit_type"], row["line_rank"])
        groups.setdefault(key, []).append(player)

    forward_lines = pick_lines(groups, "F3", 4, 2)
    defense_pairs = pick_lines(groups, "D2", 3, 1)


    # Build out coach_summary
    summary = {}
    summary["record"] = stat_builder(results_record["record"], results_record["sample_size"], confidence_builder(results_record["sample_size"]))
    summary["lastTen"] = stat_builder(results_record["last_ten"], 10, confidence_builder(10))
    summary["restDays"] = stat_builder(results_record["restDays"], results_record["sample_size"], confidence_builder(results_record["sample_size"]))
    summary["backToBack"] = stat_builder(results_record["backToBack"], results_record["sample_size"], confidence_builder(results_record["sample_size"]))
    summary["keys"] = []
    summary["videoChecks"] = []
    summary["forwardLines"] = forward_lines
    summary["defensePairs"] = defense_pairs
    summary["goalie"] = {"name":goalies_record["player_name"], 
                         "savePct":stat_builder(f"{goalies_record["save_percentage"]:.3f}".lstrip("0"), goalies_record["full_season_sample_size"], goalies_record["confidence"]),
                         "lastTenSavePct": stat_builder(f"{goalies_record["last_10_save_percentage"]:.3f}".lstrip("0"), goalies_record["last_10_sample_size"], goalies_record["last_10_confidence"]),
                         "startConfidence": stat_builder(goalies_record["startConfidence"], goalies_record["count_of_starts"], confidence_builder(goalies_record["count_of_starts"]), isEstimate=True)
                        }
    summary["powerPlay"] = stat_builder(f"{pp_pk_record["pp_percentage"]:.1f}%", results_record["sample_size"], confidence_builder(results_record["sample_size"]))
    summary["powerPlayRank"] = stat_builder(ordinal(pp_pk_record["pp_rank"]), 32, "high")
    summary["penaltyKill"] = stat_builder(f"{pp_pk_record["pk_percentage"]:.1f}%", results_record["sample_size"], confidence_builder(results_record["sample_size"]))
    summary["penaltyKillRank"] = stat_builder(ordinal(pp_pk_record["pk_rank"]), 32, "high")

    return summary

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

def write_report(team: str) -> dict:
    # Assemble final JSON structure
    reports = build_report(DB_PATH, team)
    validation(reports)

    latest_path = Path(REPORT_JSON)
    meta = reports["meta"]
    game_day = datetime.fromisoformat(meta["gameDate"]).astimezone(ZoneInfo("America/New_York")).date()
    game_path_file = f"prescout_{meta['team']}_{meta['opponent']}_{game_day}.json"
    game_path = get_versioned_path(ARCHIVE_DIR / game_path_file)
    index_path = ARCHIVE_DIR / "index.json"


    latest_path.parent.mkdir(parents=True, exist_ok=True)
    index_path.parent.mkdir(parents=True, exist_ok=True)
    with latest_path.open("w", encoding="utf-8") as f:
        json.dump(reports, f, indent=4)

    with game_path.open("w", encoding="utf-8") as f:
        json.dump(reports, f, indent=4)

    with duckdb.connect(str(DB_PATH), read_only=True) as con:
        index = build_index(con, team_abbrev=reports["meta"]["team"], start_date=reports["meta"]["gameDate"], opponent=reports["meta"]["opponent"], meta=meta, filename=game_path.name)


    entries = []
    if index_path.exists() and index_path.stat().st_size > 0:
        content = index_path.read_text(encoding="utf-8").strip()
        if content:
            entries = json.loads(content)

    entries.append(index)
    entries.sort(key=lambda e: e["generatedAt"], reverse=True)

    with index_path.open("w", encoding="utf-8") as f:
        json.dump(entries, f, indent=4)

    #print(json.dumps(reports, indent=2))

    output = {}
    output["opponent"] = reports["meta"]["opponent"]
    output["gameDate"] = reports["meta"]["gameDate"]
    output["filename"] = game_path.name
    output["dataThroughDate"] = reports["meta"]["dataThroughDate"]

    return output

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--team", default="DET")
    parser.add_argument("--rebuild-index", action="store_true")
    args = parser.parse_args()

    if args.rebuild_index:
        rebuild_index()
    else:
        result = write_report(team=args.team)
        print(f"Generated report for {args.team}: {json.dumps(result, indent=2)}")