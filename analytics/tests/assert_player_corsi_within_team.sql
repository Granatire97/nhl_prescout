{{ config(severity='error') }}
SELECT 
    *,
FROM {{ref("fct_player_games")}} p 
JOIN {{ref("fct_team_game_strength")}} t 
    ON p.game_id = t.game_id
    AND p.team_abbrev = t.team_abbrev
WHERE t.strength_bucket = '5v5' AND ((p.corsi_for_5v5 > t.corsi_for) OR (p.corsi_against_5v5 > t.corsi_against))