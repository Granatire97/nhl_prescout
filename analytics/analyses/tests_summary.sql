WITH last_game AS (
    SELECT 
        *,
        LAG(game_date) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_game,
        LAG(decision) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS last_decision,
        LAG(game_date) OVER (PARTITION BY season, game_type, team_abbrev ORDER BY game_date, game_id, team_abbrev) AS data_through
    FROM warehouse.fct_team_games
    WHERE game_type = 2
),
next_game_info AS (
    SELECT
        lg.season,
        lg.game_id,
        lg.team_abbrev,
        lg.opponent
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
    FROM warehouse.fct_team_games t
    JOIN next_game_info g
        ON g.game_id = t.game_id 
        AND g.opponent = t.team_abbrev
),
team_results AS (
    SELECT
        a.season,
        a.team_abbrev,
        a.restDays,
        a.backToBack,
        COUNT(*) FILTER (WHERE b.decision = 'W') AS wins,
        COUNT(*) FILTER (WHERE b.decision = 'L') AS losses,
        COUNT(*) FILTER (WHERE b.decision = 'OTL') AS ot_losses,
    FROM next_game_details a 
    JOIN warehouse.fct_team_games b 
        ON a.team_abbrev = b.team_abbrev
        AND a.season = b.season
    GROUP BY ALL
),
last_ten AS (
    SELECT
        b.team_abbrev AS opponent,
        b.decision AS decision,
    FROM next_game_details a 
    JOIN warehouse.fct_team_games b 
        ON a.team_abbrev = b.team_abbrev
        AND a.season = b.season
    WHERE b.decision IS NOT NULL 
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY b.team_abbrev 
        ORDER BY b.game_date DESC
    ) <= 10
),
last_ten_record AS (
    SELECT 
        opponent,
        COUNT(*) FILTER (WHERE b.decision = 'W') AS wins,
        COUNT(*) FILTER (WHERE b.decision = 'L') AS losses,
        COUNT(*) FILTER (WHERE b.decision = 'OTL') AS ot_losses
    FROM last_ten b
    GROUP BY opponent
)
SELECT
    r.season,
    r.wins + r.losses + r.ot_losses AS sample_size,
    concat_ws('-', r.wins, r.losses, r.ot_losses) AS record,
    concat_ws('-', t.wins, t.losses, t.ot_losses) AS last_ten,
    restDays,
    backToBack
FROM team_results r
JOIN last_ten_record t
    ON r.team_abbrev = t.opponent