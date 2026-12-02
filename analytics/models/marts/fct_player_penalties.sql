{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key='game_id'
    )
}}
WITH penalty_info AS (
    SELECT 
        game_id,
        event_team_abbrev AS team_abbrev,
        opponent AS opponent, 
        details->>'committedByPlayerId' AS player_id,
        details->>'drawnByPlayerId' AS opponent_id,
        period,
        details->>'typeCode' AS penalty_type,
        (details->>'duration')::INT AS pim,
        (details->>'descKey') AS reason
    FROM {{ ref("fct_events") }}
    WHERE type_desc_key = 'penalty'
    AND (details->>'typeCode') IN ('MIN', 'MAJ', 'MAT', 'MIS', 'GAM')
    AND game_id = 2025020461
),
penalties_taken AS (
    SELECT 
        i.game_id, 
        i.team_abbrev,
        i.player_id,
        i.period,
        COUNT(*) AS penalties_taken,
        SUM(i.pim) AS pim,
        list(i.reason) AS penalty_types
    FROM penalty_info i
    WHERE i.player_id IS NOT NULL 
    GROUP BY ALL 
),
penalties_drawn AS (
    SELECT 
        game_id,
        opponent AS team_abbrev,
        opponent_id AS player_id,
        period,
        COUNT(*) AS penalties_drawn
    FROM penalty_info
    WHERE opponent_id IS NOT NULL 
    GROUP BY ALL 
)
SELECT 
    coalesce(t.game_id, d.game_id) AS game_id, 
    coalesce(t.team_abbrev, d.team_abbrev) AS team_abbrev, 
    coalesce(t.player_id, d.player_id) AS player_id, 
    coalesce(t.period, d.period) AS period, 
    coalesce(penalties_taken, 0) AS penalties_taken, 
    coalesce(pim, 0) AS pim,
    coalesce(d.penalties_drawn, 0) AS penalties_drawn, 
    coalesce(t.penalty_types, []::VARCHAR[]) AS penalty_types,
    current_timestamp AS loaded_at
FROM penalties_taken t
FULL JOIN penalties_drawn d 
    ON t.game_id = d.game_id
    AND t.team_abbrev = d.team_abbrev
    AND t.player_id = d.player_id
    AND t.period = d.period
ORDER BY game_id, period, player_id
