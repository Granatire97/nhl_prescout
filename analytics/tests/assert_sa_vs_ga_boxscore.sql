{{ config(severity='error') }}
SELECT 
    g.shots_against AS goalie_info_shots_against, 
    g.goals_against AS goalie_info_goals_against,
    b.shots_against AS boxscore_info_shots_against,
    b.goals_against AS boxscore_info_goals_against
FROM {{ref("fct_goalie_games")}} g 
JOIN {{ref("stg_boxscore_players")}} b 
    ON g.game_id = b.game_id
    AND g.team_abbrev = b.team_abbrev
    AND g.player_id = b.player_id
WHERE abs(goalie_info_shots_against - boxscore_info_shots_against) > 1 OR abs(goalie_info_goals_against - boxscore_info_goals_against) > 1
