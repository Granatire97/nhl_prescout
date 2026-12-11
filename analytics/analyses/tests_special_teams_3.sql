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
penalties_player AS (
    SELECT 
        p.player_id,
        SUM(p.penalties_taken) AS taken,
        SUM(p.penalties_drawn) AS drawn
    FROM next_game_details n 
    JOIN warehouse.fct_team_games t
        ON n.team_abbrev = t.team_abbrev
        AND n.season = t.season
    JOIN warehouse.fct_player_penalties p 
        ON t.game_id = p.game_id
        AND p.team_abbrev = n.team_abbrev
    GROUP BY p.player_id
),
top_period AS (
    SELECT 
        p.player_id,
        p.period,
        SUM(p.penalties_taken) AS taken,
    FROM next_game_details n 
    JOIN warehouse.fct_team_games t
        ON n.team_abbrev = t.team_abbrev
        AND n.season = t.season
    JOIN warehouse.fct_player_penalties p 
        ON t.game_id = p.game_id
        AND p.team_abbrev = n.team_abbrev
    GROUP BY p.player_id, p.period 
    QUALIFY ROW_NUMBER() OVER (PARTITION BY p.player_id ORDER BY taken DESC, period) = 1
),
player_info AS (
    SELECT 
        g.season, 
        g.team_abbrev, 
        g.player_id,
        COUNT(*) AS games
    FROM warehouse.fct_player_games g 
    JOIN next_game_details d 
        ON d.season = g.season
        AND d.team_abbrev = g.team_abbrev
    GROUP BY ALL 
)
SELECT 
    d.player_name, 
    p.taken, 
    p.drawn, 
    i.games,
    t.period,
    t.taken AS period_taken
FROM penalties_player p
JOIN top_period t
    ON p.player_id = t.player_id 
JOIN player_info i 
    ON i.player_id = p.player_id
JOIN warehouse.dim_players d
    ON d.player_id = p.player_id 
    AND d.season = i.season
ORDER BY p.taken DESC