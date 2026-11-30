{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key='game_id'
    )
}}
WITH boxscore AS (
    SELECT 
        game_id, 
        player_id, 
        team_abbrev,
        is_starter,
        toi_seconds
    FROM {{ ref("stg_boxscore_players") }}
    WHERE position = 'G' AND toi_seconds > 0
),
game_info AS (
    SELECT 
        g.season,
        g.game_date,
        b.*,
        g.opponent
    FROM boxscore b 
    JOIN {{ ref("fct_team_games") }} g 
        ON b.game_id = g.game_id
        AND b.team_abbrev = g.team_abbrev
),
goalie_stats AS (
    SELECT
        g.*, 
        COUNT(*) FILTER (WHERE (e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id) AS shots_against,
        COUNT(*) FILTER (WHERE (e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id) AS goals_against,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5') AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_5v5,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5') AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_5v5,
        COUNT(*) FILTER (WHERE (e.strength_state = 'PP' AND g.team_abbrev <> e.event_team_abbrev) AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_pk,
        COUNT(*) FILTER (WHERE (e.strength_state = 'PP' AND g.team_abbrev <> e.event_team_abbrev) AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_pk,
        COUNT(*) FILTER (WHERE (e.strength_state = 'PK' AND g.team_abbrev <> e.event_team_abbrev) AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_pp,
        COUNT(*) FILTER (WHERE (e.strength_state = 'PK' AND g.team_abbrev <> e.event_team_abbrev) AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_pp,
        COUNT(*) FILTER (WHERE e.shot_distance < 20 AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_under20,
        COUNT(*) FILTER (WHERE 20 <= e.shot_distance AND e.shot_distance < 40 AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_20to40,
        COUNT(*) FILTER (WHERE e.shot_distance >= 40 AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_40plus,
        COUNT(*) FILTER (WHERE e.shot_distance < 20 AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_under20,
        COUNT(*) FILTER (WHERE 20 <= e.shot_distance AND e.shot_distance < 40 AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_20to40,
        COUNT(*) FILTER (WHERE e.shot_distance >= 40 AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_40plus,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'tip-in' AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_tip_ins,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'tip-in' AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_tip_ins,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'deflected' AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_deflected,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'deflected' AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_deflected,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'backhand' AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_backhand,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'backhand' AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_backhand,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'slap' AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_slap,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'slap' AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_slap,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'wrist' AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_wrist,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'wrist' AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_wrist,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'snap' AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_snap,
        COUNT(*) FILTER (WHERE e.details->>'shotType' = 'snap' AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_snap,
        COUNT(*) FILTER (WHERE coalesce(e.details->>'shotType', 'unknown') NOT IN ('tip-in', 'deflected', 'backhand', 'slap', 'wrist', 'snap') AND ((e.type_desc_key IN ('shot-on-goal', 'goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS shots_against_other,
        COUNT(*) FILTER (WHERE coalesce(e.details->>'shotType', 'unknown') NOT IN ('tip-in', 'deflected', 'backhand', 'slap', 'wrist', 'snap') AND ((e.type_desc_key IN ('goal')) AND (e.details->>'goalieInNetId')::INT = g.player_id)) AS goals_against_other,
    FROM game_info g
    JOIN {{ref("fct_events")}} e
        ON g.game_id = e.game_id
    WHERE e.strength_state <> 'PS'
    GROUP BY ALL
)
SELECT 
    *, 
    current_timestamp AS loaded_at
FROM goalie_stats
