{{ config(severity='warn') }}
WITH goalie_info AS (
    SELECT 
        g.game_id,
        g.team_abbrev,
        g.toi_seconds
    FROM {{ref("fct_goalie_games")}} g
),
events_info AS (
    SELECT 
        g.*,
        max(e.event_game_seconds) AS game_length
    FROM goalie_info g
    JOIN {{ref("fct_events")}} e
    ON g.game_id = e.game_id
    GROUP BY ALL

),
goalies_used AS (
    SELECT 
        game_id, 
        team_abbrev,
        COUNT(*) as goalies_used
    FROM {{ref("fct_goalie_games")}} g
    GROUP BY game_id, team_abbrev
)
SELECT 
    e.*
FROM events_info e
JOIN goalies_used g
    ON e.game_id = g.game_id 
    AND e.team_abbrev = g.team_abbrev
WHERE toi_seconds < game_length - 180 AND goalies_used = 1