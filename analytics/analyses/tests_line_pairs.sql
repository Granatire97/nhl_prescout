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
        u.unit_type,
        u.unit_players,
        SUM(u.toi_seconds) AS total_toi
    FROM warehouse.fct_unit_games u
    JOIN last_10_game_played g
        ON u.game_id = g.game_id
        AND u.team_abbrev = g.team_abbrev
        AND u.season = g.season
    WHERE u.unit_type IN ('F3', 'D2')
    GROUP BY u.unit_type, u.unit_players
),
ranked_units AS (
    SELECT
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
    WHERE (unit_type = 'F3' AND line_rank <= 4)
        OR (unit_type = 'D2' AND line_rank <= 3)
),
player_unnest AS (
    SELECT
        t.*,
        unnest(t.unit_players) AS player_id
    FROM top_units t
),
player_info AS (
    SELECT 
        u.*,
        g.game_date,
        g.game_id,
        p.season,
        g.position,
        g.toi_all_seconds,
    FROM player_unnest u
    JOIN warehouse.fct_player_games g 
        ON u.player_id = g.player_id
    JOIN last_10_game_played p 
        ON p.game_id = g.game_id
        AND p.team_abbrev = g.team_abbrev
),
toi_last_10 AS (
    SELECT  
        season,
        player_id,
        position,
        unit_type,
        line_rank,
        toi_all_seconds,
        ROW_NUMBER() OVER (PARTITION BY player_id, unit_type, line_rank ORDER BY game_date DESC, game_id DESC) AS game_number
    FROM player_info
),
avg_toi AS (
    SELECT
        t.player_id,
        ANY_VALUE(t.position) AS position,
        ANY_VALUE(t.season) AS season,
        d.player_name,
        t.unit_type, 
        t.line_rank,
        COUNT(*) AS sampleSize,
        ROUND(AVG(t.toi_all_seconds)) AS overall_avg_toi,
        ROUND(AVG(t.toi_all_seconds) FILTER (WHERE t.game_number BETWEEN 1 AND 5), 2) AS avg_toi_last_5,
        ROUND(AVG(t.toi_all_seconds) FILTER (WHERE t.game_number BETWEEN 6 AND 10), 2) AS avg_toi_prev_5
    FROM toi_last_10 t
    JOIN warehouse.dim_players d
    ON t.player_id = d.player_id 
    AND t.season = d.season 
    WHERE t.game_number <= 10
    GROUP BY t.player_id, d.player_name, t.unit_type, t.line_rank
)
SELECT
    a.*,
    CASE 
        WHEN (a.avg_toi_last_5 - a.avg_toi_prev_5) >= 60 THEN 'up'
        WHEN (a.avg_toi_last_5 - a.avg_toi_prev_5 ) <= -60 THEN 'down'
        ELSE 'flat'
    END AS toi_trend
FROM avg_toi a
