{{ config(severity='warn') }}
SELECT
    *
FROM {{ ref("fct_team_special_teams")}} 
WHERE pp_opportunities < pp_goals_for