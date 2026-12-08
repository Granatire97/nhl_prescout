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
last_game_played AS (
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
    QUALIFY ROW_NUMBER() OVER (ORDER BY g.game_date DESC) = 1
),
player_info AS (
    SELECT 
        g.player_id,
        gd.backToBack,
        gd.season
    FROM last_game_played gd
    JOIN warehouse.fct_goalie_games g 
        ON gd.game_id = g.game_id
        AND g.team_abbrev = gd.team_abbrev
    WHERE g.is_starter
),
player_name AS (
    SELECT 
        i.player_id,
        n.player_name,
        i.season,
        i.backToBack
    FROM player_info i
    LEFT JOIN warehouse.dim_players n
    ON i.player_id = n.player_id
    AND i.season = n.season
),
player_details AS (
    SELECT 
        n.player_id,
        n.player_name,
        SUM(g.shots_against) AS total_shots_against,
        SUM(g.goals_against) AS total_goals_against,
        COUNT(*) FILTER (WHERE g.is_starter) AS count_of_starts,
        n.backToBack
    FROM player_name n
    JOIN warehouse.fct_goalie_games g
        ON g.player_id = n.player_id 
        AND g.season = n.season
    GROUP BY ALL 
),
last_ten AS (
    SELECT
        b.team_abbrev,
        b.player_id AS player_id,
        b.shots_against,
        b.goals_against
    FROM player_name a 
    JOIN warehouse.fct_goalie_games b 
        ON a.player_id = b.player_id
        AND a.season = b.season
    WHERE b.player_id IS NOT NULL 
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY b.player_id 
        ORDER BY b.game_date DESC
    ) <= 10
),
last_ten_record AS (
    SELECT 
        player_id,
        SUM(g.shots_against) AS total_shots_against,
        SUM(g.goals_against) AS total_goals_against
    FROM last_ten g
    GROUP BY player_id
)
SELECT
    d.player_id,
    d.player_name, 
    d.count_of_starts,
    d.total_shots_against AS full_season_sample_size,
    ROUND(((d.total_shots_against - d.total_goals_against) / d.total_shots_against), 3) AS save_percentage,
    CASE 
        WHEN d.total_shots_against >= 300 THEN 'high'
        WHEN d.total_shots_against >= 100 AND d.total_shots_against < 300 THEN 'medium' 
        WHEN d.total_shots_against < 100 THEN 'low'
    END AS confidence,
    t.total_shots_against AS last_10_sample_size,
    ROUND(((t.total_shots_against - t.total_goals_against) / t.total_shots_against), 3) AS last_10_save_percentage,
    CASE 
        WHEN t.total_shots_against >= 300 THEN 'high'
        WHEN t.total_shots_against >= 100 AND t.total_shots_against < 300 THEN 'medium' 
        WHEN t.total_shots_against < 100 THEN 'low'
    END AS last_10_confidence,
    CASE
        WHEN d.backToBack OR d.count_of_starts < 15 THEN 'Uncertain'
        ELSE 'Likely'
    END AS startConfidence
FROM player_details d
JOIN last_ten_record t
ON d.player_id = t.player_id 
