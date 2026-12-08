WITH sums AS (
    SELECT 
        team_abbrev,
        season,
        SUM(pp_goals_for) AS total_pp_goals_for,
        SUM(pp_opportunities) AS total_pp_opportunities,
        SUM(times_shorthanded) AS total_shorthanded,
        SUM(pp_goals_against) AS total_pp_goals_against
    FROM warehouse.fct_team_special_teams
    GROUP BY ALL 
)
SELECT 
    season, 
    team_abbrev,
    ROUND((total_pp_goals_for / total_pp_opportunities) * 100, 2) AS pp_percentage,
    ROUND(((total_shorthanded - total_pp_goals_against) / total_shorthanded) * 100, 2) AS pk_percentage,
    RANK() OVER (PARTITION BY season ORDER BY pp_percentage DESC) AS pp_rank,
    RANK() OVER (PARTITION BY season ORDER BY pk_percentage DESC) AS pk_rank
FROM sums
WHERE season = 20262027