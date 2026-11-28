{{ config(severity='error') }}
SELECT 
    *,
FROM {{ref("fct_player_games")}} p 
JOIN {{ref("stg_boxscore_players")}} b
    ON p.game_id = b.game_id
    AND p.player_id = b.player_id
WHERE b.goals != p.goals OR b.assists != p.assists