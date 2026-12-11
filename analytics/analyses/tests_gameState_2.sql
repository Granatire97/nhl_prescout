WITH last_game AS (
    SELECT 
        *,
        LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision
    FROM warehouse.fct_team_games
    WHERE game_type = 2
),
next_game_info AS (
    SELECT
        lg.season,
        lg.game_id,
        lg.team_abbrev,
        lg.opponent,
    FROM last_game lg
    WHERE team_abbrev = 'DET'
        AND lg.decision IS NULL 
        AND lg.last_decision IS NOT NULL
        AND lg.game_date >= current_date
),
next_game_details AS (
    SELECT 
        t.team_abbrev AS team_abbrev,
        t.rest_days AS restDays,
        t.is_back_to_back AS backToBack,
        g.season AS season
    FROM last_game t
    JOIN next_game_info g
        ON g.game_id = t.game_id 
        AND g.opponent = t.team_abbrev
),
team_events AS (
    SELECT 
        d.team_abbrev,
        e.*
    FROM next_game_details d 
    JOIN warehouse.fct_team_games t 
        ON d.team_abbrev = t.team_abbrev
        AND t.season = d.season
        AND t.game_type = 2
    JOIN warehouse.fct_events e 
        ON e.game_id = t.game_id
    WHERE e.period_type <> 'SO'
)
SELECT 
    period, 
    COUNT(*) FILTER (WHERE event_team_abbrev = team_abbrev AND type_desc_key = 'goal') AS goals_for,
    COUNT(*) FILTER (WHERE event_team_abbrev <> team_abbrev AND type_desc_key = 'goal') AS goals_against,
    COUNT(DISTINCT game_id) AS games_played
FROM team_events
WHERE period <= 3
GROUP BY period 
ORDER BY period 