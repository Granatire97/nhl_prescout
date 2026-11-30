{{ config(severity='error') }}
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

)
SELECT 
    *
FROM events_info 
WHERE toi_seconds > game_length + 5