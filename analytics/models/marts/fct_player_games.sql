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
        position,
        goals,
        assists,
        goals + assists AS points,
        shots_on_goal AS shots,
        toi_seconds AS toi_all_seconds
    FROM {{ ref("stg_boxscore_players")}}
    WHERE position <> 'G'
),
game_info AS (
    SELECT 
        tg.season, 
        tg.game_date,
        tg.game_type, 
        tg.opponent, 
        b.*
    FROM boxscore b 
    JOIN {{ ref("fct_team_games") }} tg
        ON tg.game_id = b.game_id 
            AND tg.team_abbrev = b.team_abbrev

),
shift_games AS(
    SELECT DISTINCT game_id 
    FROM {{ref("stg_shifts")}}
),
has_shifts AS (
    SELECT 
        g.*,
        sg.game_id IS NOT NULL AS has_shifts
    FROM game_info g
    LEFT JOIN shift_games sg
        ON sg.game_id = g.game_id
),
toi_strength_seconds AS (
    SELECT 
        s.game_id, 
        s.team_abbrev,
        s.player_id,
        SUM(si.duration_seconds) FILTER (WHERE si.skater_state = '5v5') AS toi_5v5_seconds,
        SUM(si.duration_seconds) FILTER (WHERE si.strength_state = 'PP') AS toi_pp_seconds,
        SUM(si.duration_seconds) FILTER (WHERE si.strength_state = 'PK') AS toi_pk_seconds
    FROM {{ref("stg_shifts")}} s
    JOIN {{ref("int_strength_intervals")}} si 
        ON s.game_id = si.game_id 
        AND s.team_abbrev = si.team_abbrev
        AND s.start_game_seconds <= si.interval_start 
        AND s.end_game_seconds >= si.interval_end
    GROUP BY s.game_id, s.team_abbrev, s.player_id
),
ixf_counts AS (
    SELECT 
        s.*,
        COUNT(*) FILTER (WHERE ((e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal')) AND e.period_type <> 'SO') AS ixf
    FROM has_shifts s
    LEFT JOIN {{ref("fct_events")}} e 
        ON s.game_id = e.game_id
        AND (s.player_id = CAST(e.details ->> 'shootingPlayerId' AS INTEGER) OR s.player_id = CAST(e.details ->> 'scoringPlayerId' AS INTEGER))
    GROUP BY ALL
),
on_ice AS (
    SELECT 
        s.*,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5' AND (list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_for_5v5,
        COUNT(*) FILTER (WHERE (e.is_slot AND e.skater_state = '5v5' AND (list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS slot_corsi_for_5v5,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5' AND (list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_for_5v5,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5' AND (list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_for_5v5,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5' AND (list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'goal'))) AS goals_for_5v5,
        COUNT(*) FILTER (WHERE ((list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_for_all,
        COUNT(*) FILTER (WHERE (e.is_slot AND ((list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal')))) AS slot_corsi_for_all,
        COUNT(*) FILTER (WHERE ((list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_for_all,
        COUNT(*) FILTER (WHERE ((list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_for_all,
        COUNT(*) FILTER (WHERE ((list_contains(e.event_team_forward_ids, s.player_id) OR list_contains(e.event_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'goal'))) AS goals_for_all,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5' AND (list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_against_5v5,
        COUNT(*) FILTER (WHERE (e.is_slot AND e.skater_state = '5v5' AND (list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS slot_corsi_against_5v5,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5' AND (list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_against_5v5,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5' AND (list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_against_5v5,
        COUNT(*) FILTER (WHERE (e.skater_state = '5v5' AND (list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'goal'))) AS goals_against_5v5,
        COUNT(*) FILTER (WHERE ((list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_against_all,
        COUNT(*) FILTER (WHERE (e.is_slot AND ((list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal')))) AS slot_corsi_against_all,
        COUNT(*) FILTER (WHERE ((list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'goal'))) AS fenwick_against_all,
        COUNT(*) FILTER (WHERE ((list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'goal'))) AS shots_against_all,
        COUNT(*) FILTER (WHERE ((list_contains(e.opponent_team_forward_ids, s.player_id) OR list_contains(e.opponent_team_defenseman_ids, s.player_id)) AND (e.type_desc_key = 'goal'))) AS goals_against_all
    FROM has_shifts s
    JOIN {{ref("fct_events")}} e 
        ON s.game_id = e.game_id
    WHERE s.has_shifts
    GROUP BY ALL
),
joined AS (
    SELECT 
        i.*,
        CASE WHEN i.has_shifts THEN coalesce(tss.toi_5v5_seconds, 0) END AS toi_5v5_seconds,
        CASE WHEN i.has_shifts THEN coalesce(tss.toi_pp_seconds, 0) END AS toi_pp_seconds,
        CASE WHEN i.has_shifts THEN coalesce(tss.toi_pk_seconds, 0) END AS toi_pk_seconds,
        oi.corsi_for_5v5,
        oi.corsi_for_all,
        oi.corsi_against_5v5,
        oi.corsi_against_all,
        oi.slot_corsi_for_5v5,
        oi.slot_corsi_for_all,
        oi.slot_corsi_against_5v5,
        oi.slot_corsi_against_all,
        oi.fenwick_for_5v5,
        oi.fenwick_for_all,
        oi.fenwick_against_5v5,
        oi.fenwick_against_all,
        oi.shots_for_5v5,
        oi.shots_for_all,
        oi.shots_against_5v5,
        oi.shots_against_all,
        oi.goals_for_5v5,
        oi.goals_for_all,
        oi.goals_against_5v5,
        oi.goals_against_all
    FROM ixf_counts i 
    LEFT JOIN toi_strength_seconds tss
        ON i.game_id = tss.game_id 
        AND i.player_id = tss.player_id
    LEFT JOIN on_ice oi
        ON i.game_id = oi.game_id 
        AND i.player_id = oi.player_id
),
streak_groups AS (
    SELECT 
        *,
        CASE WHEN points > 0 THEN 1 ELSE 0 END AS has_point,
        -- Running count of pointless games creates a new group_id after every 0-point game
        SUM(CASE WHEN points = 0 THEN 1 ELSE 0 END) OVER (
            PARTITION BY player_id, season
            ORDER BY game_date, game_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS group_id
    FROM joined
),
streak_runs AS (
    SELECT 
        *,
        -- Running count of point games inside each group (0 on a pointless game, 1, 2, 3... on consecutive point games)
        SUM(has_point) OVER (
            PARTITION BY player_id, season, group_id
            ORDER BY game_date, game_id
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS streak
    FROM streak_groups
)
SELECT 
    * EXCLUDE (has_point, group_id, streak),
    -- Shift the streak down by 1 game so each row reflects the streak entering the game
    CAST (
        COALESCE(
            LAG(streak) OVER (
                PARTITION BY player_id, season
                ORDER BY game_date, game_id
            ), 
            0
        ) AS INT 
    ) AS point_streak_entering,
    current_timestamp AS loaded_at
FROM streak_runs