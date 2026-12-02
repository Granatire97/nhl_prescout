{{
    config(
        materialized='incremental',
        incremental_strategy='delete+insert',
        unique_key='game_id'
    )
}}
WITH pp_seconds AS (
    SELECT 
        season,
        game_id,
        game_date,
        game_type,
        team_abbrev,
        opponent,
        toi_seconds AS pp_toi_seconds
    FROM {{ ref("fct_team_game_strength") }}
    WHERE strength_bucket = 'PP'
),
special_goals_for AS (
    SELECT 
        p.*,
        COUNT(*) FILTER (WHERE (e.type_desc_key = 'goal') AND (e.strength_state = 'PP' OR (e.strength_state = 'EA' AND e.event_skaters - 1 > e.opp_skaters) OR (e.strength_state = 'EN' AND e.event_skaters > e.opp_skaters - 1))) AS pp_goals_for,
        COUNT(*) FILTER (WHERE (e.type_desc_key = 'goal') AND (e.strength_state = 'PK' OR (e.strength_state = 'EA' AND e.event_skaters - 1 < e.opp_skaters) OR (e.strength_state = 'EN' AND e.event_skaters < e.opp_skaters - 1))) AS sh_goals_for
    FROM pp_seconds p 
    JOIN {{ ref("fct_events")}} e
        ON  e.game_id = p.game_id
        AND e.event_team_abbrev = p.team_abbrev
    GROUP BY p.season, p.game_id, p.game_date, p.game_type, p.team_abbrev, p.opponent, p.pp_toi_seconds

),
special_goals_against AS (
    SELECT 
        a.*,
        coalesce(b.pp_goals_for, 0)       AS pp_goals_against,
        coalesce(b.sh_goals_for, 0)       AS sh_goals_against
    FROM special_goals_for a
    FULL OUTER JOIN special_goals_for b
        ON a.game_id = b.game_id
        AND a.team_abbrev <> b.team_abbrev
),
penalties AS (
    SELECT 
        game_id, 
        event_game_seconds, 
        event_team_abbrev, 
        home_team_abbrev, 
        away_team_abbrev,
        (details->>'duration')::INT AS duration
    FROM {{ ref("fct_events") }}
    WHERE type_desc_key = 'penalty'
      AND (details->>'typeCode') IN ('MIN', 'BEN', 'MAJ', 'MAT')
),
offsets AS (
    SELECT 
        game_id, 
        event_game_seconds, 
        duration, 
        home_team_abbrev, 
        away_team_abbrev,
        count(*) FILTER (WHERE event_team_abbrev = home_team_abbrev) AS home_n,
        count(*) FILTER (WHERE event_team_abbrev = away_team_abbrev) AS away_n
    FROM penalties
    GROUP BY ALL
),
shorthanded AS (
    SELECT 
        game_id, 
        home_team_abbrev AS team_abbrev,
        sum(greatest(home_n - away_n, 0)) AS times_shorthanded
    FROM offsets
    GROUP BY game_id, home_team_abbrev

    UNION ALL

    SELECT 
        game_id, 
        away_team_abbrev AS team_abbrev,
        sum(greatest(away_n - home_n, 0)) AS times_shorthanded
    FROM offsets
    GROUP BY game_id, away_team_abbrev
)
SELECT 
    s.*,
    CAST(coalesce(op.times_shorthanded, 0) AS INTEGER) AS pp_opportunities,
    CAST(coalesce(sh.times_shorthanded, 0) AS INTEGER) AS times_shorthanded,
    current_timestamp AS loaded_at
FROM special_goals_against s
LEFT JOIN shorthanded sh
    ON sh.game_id = s.game_id 
    AND sh.team_abbrev = s.team_abbrev
LEFT JOIN shorthanded op
    ON op.game_id = s.game_id 
    AND op.team_abbrev = s.opponent