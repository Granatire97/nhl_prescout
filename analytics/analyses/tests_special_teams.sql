-- SELECT *
-- FROM warehouse.fct_unit_games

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
last_10_game_played AS (
    SELECT
        g.game_id,
        d.team_abbrev,
        d.season,
        d.backToBack,
    FROM next_game_details d
    JOIN warehouse.fct_team_games g
        ON d.season = g.season
        AND d.team_abbrev = g.team_abbrev
    WHERE g.decision IS NOT NULL
    QUALIFY ROW_NUMBER() OVER (ORDER BY g.game_date DESC) <= 10
),
group_units AS (
    SELECT 
        u.season,
        u.unit_type,
        u.unit_players,
        SUM(u.toi_seconds) AS total_toi
    FROM warehouse.fct_unit_games u
    JOIN last_10_game_played g
        ON u.game_id = g.game_id
        AND u.team_abbrev = g.team_abbrev
        AND u.season = g.season
    WHERE u.unit_type IN ('PP')
    GROUP BY u.unit_type, u.unit_players, u.season
),
ranked_units AS (
    SELECT
        u.season,
        u.unit_type,
        u.unit_players,
        u.totaL_toi,
        ROW_NUMBER() OVER (PARTITION BY u.unit_type ORDER BY u.total_toi DESC) AS line_rank
    FROM group_units u
),
top_units AS (
    SELECT
        *,
    FROM ranked_units
    WHERE (unit_type = 'PP' AND line_rank <= 6)
),
player_unnest AS (
    SELECT
        t.*,
        unnest(t.unit_players) AS player_id
    FROM top_units t
),
line_info AS (
    SELECT 
        u.unit_type,
        u.line_rank,
        p.player_name
    FROM player_unnest u
    JOIN warehouse.dim_players p
        ON u.player_id = p.player_id
        AND u.season = p.season
)
SELECT *
FROM line_info
ORDER BY line_rank