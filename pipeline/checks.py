import dagster as dg 
import duckdb
from pipeline.endpoints import DB_PATH
from datetime import datetime, timedelta


@dg.asset_check(asset=dg.AssetKey(["warehouse", "fct_team_games"]), blocking=True)
def freshness_check(context: dg.AssetCheckExecutionContext) -> dg.AssetCheckResult:
    latest_event = context.instance.get_latest_materialization_event(asset_key=dg.AssetKey(["warehouse", "fct_team_games"]))
    if latest_event is None:
        return dg.AssetCheckResult(passed=False,severity=dg.AssetCheckSeverity.WARN,description="Asset has no materialization event yet.")

    with duckdb.connect(str(DB_PATH), read_only=True) as con:
        schedule_game_date = con.execute("SELECT MAX(game_date) FROM staging.stg_schedule WHERE is_completed AND game_type = 2").fetchone()


    schedule_latest_data = schedule_game_date[0] if schedule_game_date else None
    if schedule_latest_data is None:
        return dg.AssetCheckResult(
            passed=False,
            severity=dg.AssetCheckSeverity.WARN,
            description="No rows found in staging.stg.schedule.",
        )

    if isinstance(schedule_latest_data, datetime):
        schedule_latest_data = schedule_latest_data.date()

    with duckdb.connect(str(DB_PATH), read_only=True) as con:
        team_game_date = con.execute("SELECT MAX(game_date) FROM warehouse.fct_team_games WHERE decision IS NOT NULL").fetchone()

    team_latest_data = team_game_date[0] if team_game_date else None
    if team_latest_data is None:
        return dg.AssetCheckResult(
            passed=False,
            severity=dg.AssetCheckSeverity.WARN,
            description="No rows found in warehouse.fct_team_games",
        )
    if isinstance(team_latest_data, datetime):
        team_latest_data = team_latest_data.date()

    gap = schedule_latest_data - team_latest_data
    passed = gap <= timedelta(days=2)


    return dg.AssetCheckResult(
        passed=passed,
        severity=dg.AssetCheckSeverity.ERROR,
        metadata={
            "schedule_latest_date": schedule_latest_data.isoformat(),
            "team_latest_date": team_latest_data.isoformat(),
            "gap_days": gap.days,
        },
    )


@dg.asset_check(asset=dg.AssetKey(["ingest", "manifest_games"]))
def shift_coverage(context: dg.AssetCheckExecutionContext) -> dg.AssetCheckResult:
    latest_event = context.instance.get_latest_materialization_event(asset_key=dg.AssetKey(["ingest", "manifest_games"]))
    if latest_event is None:
        return dg.AssetCheckResult(passed=False,severity=dg.AssetCheckSeverity.WARN,description="Asset has no materialization event yet.")

    with duckdb.connect(str(DB_PATH), read_only=True) as con:
        shift_check = con.execute(""" 
                                        SELECT 
                                            m.game_id,
                                            m.pbp_usable,
                                            m.shift_usable
                                        FROM ingest.manifest_games m 
                                        JOIN staging.stg_schedule s 
                                        ON s.game_id = m.game_id
                                        WHERE s.is_completed AND s.game_date >= CURRENT_DATE - INTERVAL 7 DAY
                                    """).fetchall()

    total_games = len(shift_check)
    if total_games == 0:
        return dg.AssetCheckResult(
        passed=True,
        severity=dg.AssetCheckSeverity.WARN,
        description="No completed games in the last 7 days.",
        metadata={"total_games": 0, "flagged_share": 0.0, "flagged_game_ids": []},
    )

    flagged_game_ids = [g for g, pbp, shift in shift_check if pbp == 1 and shift == 0]
    flagged_share = len(flagged_game_ids) / total_games
    passed = flagged_share <= 0.10

    return dg.AssetCheckResult(
        passed=passed,
        severity=dg.AssetCheckSeverity.WARN,
        description=(
            f"{len(flagged_game_ids)}/{total_games} games ({flagged_share:.1%})"
            " in the last 7 days have a shift flag."
        ),
        metadata={
            "total_games": total_games,
            "flagged_count": len(flagged_game_ids),
            "flagged_share": round(flagged_share, 4),
            "flagged_game_ids": flagged_game_ids,
        },
    )


@dg.asset_check(asset=dg.AssetKey(["warehouse", "fct_team_game_strength"]))
def row_count(context: dg.AssetCheckExecutionContext) -> dg.AssetCheckResult:
    latest_event = context.instance.get_latest_materialization_event(asset_key=dg.AssetKey(["warehouse", "fct_team_game_strength"]))
    if latest_event is None:
        return dg.AssetCheckResult(passed=False,severity=dg.AssetCheckSeverity.WARN,description="Asset has no materialization event yet.")

    with duckdb.connect(str(DB_PATH), read_only=True) as con:
        team_row_check = con.execute("""
                                            SELECT 
                                                t.game_id, 
                                                t.team_abbrev,
                                                COUNT(*) AS count
                                            FROM warehouse.fct_team_game_strength t
                                            JOIN warehouse.fct_team_games g
                                                ON t.game_id = g.game_id
                                                AND t.team_abbrev = g.team_abbrev
                                            WHERE g.decision IS NOT NULL 
                                            GROUP BY ALL 
                                            HAVING count <> 4
                                        """).fetchall()


    team_row_check_data = team_row_check[0] if team_row_check else None
    if team_row_check_data is not None:
        return dg.AssetCheckResult(
            passed=False,
            metadata={"failing_team_games": len(team_row_check)},
            severity=dg.AssetCheckSeverity.ERROR,
            description="There are rows shown that don't have every played team-game being exactly 4 rows",
        )

    return dg.AssetCheckResult(
        passed=True,
        severity=dg.AssetCheckSeverity.ERROR,
        description="Every played team-game has exactly 4 rows",
    )