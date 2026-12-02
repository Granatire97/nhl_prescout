{{ config(severity='error') }}
SELECT
    *
FROM {{ ref("fct_team_special_teams")}} a
JOIN {{ ref("fct_team_special_teams") }} b
    ON a.game_id = b.game_id
    AND a.team_abbrev != b.team_abbrev
WHERE a.pp_opportunities IS DISTINCT FROM b.times_shorthanded