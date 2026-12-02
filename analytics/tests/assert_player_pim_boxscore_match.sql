{{ config(severity='warn') }}
WITH player_info AS (
    SELECT 
        game_id, 
        player_id,
        SUM(pim) AS pim
    FROM {{ ref("fct_player_penalties")}}
    GROUP BY ALL 
),
boxscore_info AS (
    SELECT 
        game_id, 
        player_id,
        penalty_minutes
    FROM {{ref("stg_boxscore_players")}}
)
SELECT
    *
FROM player_info p
JOIN boxscore_info b
    ON p.game_id = b.game_id
    AND p.player_id = b.player_id 
WHERE p.pim IS DISTINCT FROM b.penalty_minutes


