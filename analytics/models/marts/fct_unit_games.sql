{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key='game_id'
    )
}}
WITH interval_skaters AS (
    SELECT 
        s.game_id, 
        s.team_abbrev,
        s.season,
        s.interval_start, 
        s.interval_end,
        s.strength_state,
        s.skater_state,
        rs.position,
        rs.player_id,
        sh.shift_id,
        s.duration_seconds
    FROM {{ ref("int_strength_intervals") }} s
    JOIN {{ ref("stg_shifts") }} sh
        ON sh.game_id = s.game_id
        AND sh.team_abbrev = s.team_abbrev
        AND sh.start_game_seconds <= s.interval_start
        AND sh.end_game_seconds >= s.interval_end
    JOIN {{ ref("stg_roster_spots") }} rs
        ON rs.game_id = sh.game_id
        AND rs.player_id = sh.player_id
    WHERE rs.position <> 'G'

),
interval_units AS (
    SELECT 
        season,
        game_id, 
        team_abbrev,
        interval_start,
        interval_end,
        duration_seconds,
        strength_state,
        skater_state,
        list(player_id ORDER BY player_id) FILTER (WHERE position IN ('C', 'L', 'R')) AS forwards,
        list(player_id ORDER BY player_id) FILTER (WHERE position IN ('D')) AS defenseman,
    FROM interval_skaters
    GROUP BY ALL
),
unit_toi AS (
    SELECT 
        season,
        game_id, 
        team_abbrev, 
        forwards AS unit_players,
        'F3' AS unit_type,
        SUM(duration_seconds) AS toi_seconds
    FROM interval_units
    WHERE skater_state = '5v5' AND array_length(forwards) = 3
    GROUP BY season, game_id, team_abbrev, forwards

    UNION ALL 

    SELECT 
        season,
        game_id, 
        team_abbrev, 
        defenseman AS unit_players,
        'D2' AS unit_type,
        SUM(duration_seconds) AS toi_seconds
    FROM interval_units
    WHERE skater_state = '5v5' AND array_length(defenseman) = 2
    GROUP BY season, game_id, team_abbrev, defenseman

    UNION ALL 

    SELECT
        season,
        game_id, 
        team_abbrev, 
        list_sort(list_concat(coalesce(forwards, []), coalesce(defenseman, []))) AS unit_players,
        'PP' AS unit_type,
        SUM(duration_seconds) AS toi_seconds
    FROM interval_units
    WHERE strength_state = 'PP'
    GROUP BY season, game_id, team_abbrev, unit_players
),
unit_events AS (
    SELECT 
        toi.game_id, 
        toi.team_abbrev,
        toi.unit_type, 
        toi.unit_players,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_for,
        COUNT(*) FILTER (WHERE ((e.is_slot AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal')))) AS slot_corsi_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'goal'))) AS goals_for,
        0 AS corsi_against, 0 AS slot_corsi_against, 0 AS fenwick_against, 0 AS shots_against, 0 AS goals_against
    FROM {{ref("fct_events")}} e
    JOIN unit_toi toi 
        ON e.game_id = toi.game_id 
        AND e.event_team_abbrev = toi.team_abbrev
        AND toi.unit_type = 'F3'
        AND e.event_team_forward_ids = toi.unit_players
    WHERE e.skater_state = '5v5'
    GROUP BY ALL

    UNION ALL BY NAME 

    SELECT 
        toi.game_id, 
        toi.team_abbrev,
        toi.unit_type, 
        toi.unit_players,
        0 AS corsi_for, 0 AS slot_corsi_for, 0 AS fenwick_for, 0 AS shots_for, 0 AS goals_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_against,
        COUNT(*) FILTER (WHERE ((e.is_slot AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal')))) AS slot_corsi_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'goal'))) AS goals_against
    FROM {{ref("fct_events")}} e
    JOIN unit_toi toi 
        ON e.game_id = toi.game_id 
        AND e.event_team_abbrev <> toi.team_abbrev
        AND toi.unit_type = 'F3'
        AND e.opponent_team_forward_ids = toi.unit_players
    WHERE e.skater_state = '5v5'
    GROUP BY ALL

    UNION ALL BY NAME 

        SELECT 
        toi.game_id, 
        toi.team_abbrev,
        toi.unit_type, 
        toi.unit_players,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_for,
        COUNT(*) FILTER (WHERE ((e.is_slot AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal')))) AS slot_corsi_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'goal'))) AS goals_for,
        0 AS corsi_against, 0 AS slot_corsi_against, 0 AS fenwick_against, 0 AS shots_against, 0 AS goals_against
    FROM {{ref("fct_events")}} e
    JOIN unit_toi toi 
        ON e.game_id = toi.game_id 
        AND e.event_team_abbrev = toi.team_abbrev
        AND toi.unit_type = 'D2'
        AND e.event_team_defenseman_ids = toi.unit_players
    WHERE e.skater_state = '5v5'
    GROUP BY ALL

    UNION ALL BY NAME 

    SELECT 
        toi.game_id, 
        toi.team_abbrev,
        toi.unit_type, 
        toi.unit_players,
        0 AS corsi_for, 0 AS slot_corsi_for, 0 AS fenwick_for, 0 AS shots_for, 0 AS goals_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_against,
        COUNT(*) FILTER (WHERE ((e.is_slot AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal')))) AS slot_corsi_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'goal'))) AS goals_against
    FROM {{ref("fct_events")}} e
    JOIN unit_toi toi 
        ON e.game_id = toi.game_id 
        AND e.event_team_abbrev <> toi.team_abbrev
        AND toi.unit_type = 'D2'
        AND e.opponent_team_defenseman_ids = toi.unit_players
    WHERE e.skater_state = '5v5'
    GROUP BY ALL

    UNION ALL BY NAME 

        SELECT 
        toi.game_id, 
        toi.team_abbrev,
        toi.unit_type, 
        toi.unit_players,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_for,
        COUNT(*) FILTER (WHERE ((e.is_slot AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal')))) AS slot_corsi_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'goal'))) AS goals_for,
        0 AS corsi_against, 0 AS slot_corsi_against, 0 AS fenwick_against, 0 AS shots_against, 0 AS goals_against
    FROM {{ref("fct_events")}} e
    JOIN unit_toi toi 
        ON e.game_id = toi.game_id 
        AND e.event_team_abbrev = toi.team_abbrev
        AND toi.unit_type = 'PP'
        AND list_sort(list_concat(coalesce(e.event_team_forward_ids, []), coalesce(e.event_team_defenseman_ids, []))) = toi.unit_players
    WHERE e.strength_state = 'PP'
    GROUP BY ALL

    UNION ALL BY NAME 

    SELECT 
        toi.game_id, 
        toi.team_abbrev,
        toi.unit_type, 
        toi.unit_players,
        0 AS corsi_for, 0 AS slot_corsi_for, 0 AS fenwick_for, 0 AS shots_for, 0 AS goals_for,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_against,
        COUNT(*) FILTER (WHERE ((e.is_slot AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal')))) AS slot_corsi_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_against,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'goal'))) AS goals_against
    FROM {{ref("fct_events")}} e
    JOIN unit_toi toi 
        ON e.game_id = toi.game_id 
        AND e.event_team_abbrev <> toi.team_abbrev
        AND toi.unit_type = 'PP'
        AND list_sort(list_concat(coalesce(e.opponent_team_forward_ids, []), coalesce(e.opponent_team_defenseman_ids, []))) = toi.unit_players
    WHERE e.strength_state = 'PK'
    GROUP BY ALL
),
unit_event_totals AS (
    SELECT 
        game_id, 
        team_abbrev, 
        unit_type, 
        unit_players,
        sum(corsi_for) AS corsi_for,
        sum(slot_corsi_for) AS slot_corsi_for,
        sum(corsi_against) AS corsi_against,
        sum(slot_corsi_against) AS slot_corsi_against,
        sum(fenwick_for) AS fenwick_for,
        sum(fenwick_against) AS fenwick_against,
        sum(shots_for) AS shots_for,
        sum(shots_against) AS shots_against,
        sum(goals_for) AS goals_for,
        sum(goals_against) AS goals_against
    FROM unit_events
    GROUP BY game_id, team_abbrev, unit_type, unit_players
)
SELECT 
    toi.season, 
    g.game_date, 
    toi.game_id, 
    toi.team_abbrev,
    toi.unit_type,
    array_to_string(toi.unit_players, '-') AS unit_key,
    toi.unit_players,
    toi.toi_seconds, 
    CAST(COALESCE(e.corsi_for, 0) AS INTEGER)           AS corsi_for, 
    CAST(COALESCE(e.slot_corsi_for, 0) AS INTEGER)      AS slot_corsi_for,
    CAST(COALESCE(e.corsi_against, 0) AS INTEGER)       AS corsi_against,
    CAST(COALESCE(e.slot_corsi_against, 0) AS INTEGER)  AS slot_corsi_against,
    CAST(COALESCE(e.fenwick_for, 0) AS INTEGER)         AS fenwick_for,
    CAST(COALESCE(e.fenwick_against, 0) AS INTEGER)     AS fenwick_against,
    CAST(COALESCE(e.shots_for, 0) AS INTEGER)           AS shots_for,
    CAST(COALESCE(e.shots_against, 0) AS INTEGER)       AS shots_against,
    CAST(COALESCE(e.goals_for, 0) AS INTEGER)           AS goals_for,
    CAST(COALESCE(e.goals_against, 0) AS INTEGER)       AS goals_against,
    current_timestamp AS loaded_at
FROM unit_toi toi
LEFT JOIN unit_event_totals e 
    ON toi.game_id = e.game_id
    AND toi.team_abbrev = e.team_abbrev
    AND toi.unit_type = e.unit_type
    AND toi.unit_players = e.unit_players 
JOIN {{ ref("fct_team_games") }} g 
    ON toi.game_id = g.game_id
    AND toi.team_abbrev = g.team_abbrev