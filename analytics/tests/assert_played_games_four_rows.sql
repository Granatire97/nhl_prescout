{{ config(severity='error') }}
WITH row_info AS (
    SELECT
    t.team_abbrev,
    t.game_id,
    COUNT(*) AS row_count,
    COUNT(*) = 4 AS has_four_rows
    FROM {{ref("fct_team_game_strength")}} t
    JOIN {{ref("fct_team_games")}} g 
        ON t.game_id = g.game_id 
        AND t.team_abbrev = g.team_abbrev
    WHERE g.is_completed AND g.decision IS NOT NULL
    GROUP BY t.team_abbrev, t.game_id
)
SELECT 
    * 
FROM row_info
WHERE row_count <> 4

