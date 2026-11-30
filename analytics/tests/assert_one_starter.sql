{{ config(severity='error') }}
SELECT 
    game_id,
    team_abbrev,
    SUM(is_starter::INT) AS no_of_starters
FROM {{ref("fct_goalie_games")}}
GROUP BY game_id, team_abbrev
HAVING no_of_starters <> 1
