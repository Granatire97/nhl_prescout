{{ config(severity='error') }}
SELECT 
    game_id,
    team_abbrev,
    is_starter::INT AS no_of_starters
FROM {{ref("fct_goalie_games")}}
WHERE no_of_starters > 1
GROUP BY game_id, team_abbrev, no_of_starters
