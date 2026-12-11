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
    WHERE team_abbrev = 'DET'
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