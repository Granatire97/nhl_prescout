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
starter AS (
    SELECT
        l.season,
        g.player_id
    FROM last_game_played l
    JOIN warehouse.fct_goalie_games g
        ON l.game_id = g.game_id
        AND l.team_abbrev = g.team_abbrev
    WHERE g.is_starter
),
player_info AS (
    SELECT 
        g.player_id,
        s.season,
        SUM(g.shots_against_under20) AS shots_against_under20, 
        SUM(g.shots_against_20to40) AS shots_against_20to40, 
        SUM(g.shots_against_40plus) AS shots_against_40plus, 
        SUM(g.goals_against_under20) AS goals_against_under20, 
        SUM(g.goals_against_20to40) AS goals_against_20to40,
        SUM(g.goals_against_40plus) AS goals_against_40plus,
        SUM(g.shots_against_tip_ins) AS shots_against_tip_ins,
        SUM(g.goals_against_tip_ins) AS goals_against_tip_ins,
        SUM(g.shots_against_deflected) AS shots_against_deflected,
        SUM(g.goals_against_deflected) AS goals_against_deflected,
        SUM(g.shots_against_backhand) AS shots_against_backhand,
        SUM(g.goals_against_backhand) AS goals_against_backhand,
        SUM(g.shots_against_slap) AS shots_against_slap,
        SUM(g.goals_against_slap) AS goals_against_slap,
        SUM(g.shots_against_wrist) AS shots_against_wrist,
        SUM(g.goals_against_wrist) AS goals_against_wrist,
        SUM(g.shots_against_snap) AS shots_against_snap,
        SUM(g.goals_against_snap) AS goals_against_snap,
        SUM(g.shots_against_other) AS shots_against_other,
        SUM(g.goals_against_other) AS goals_against_other
    FROM starter s
    JOIN warehouse.fct_goalie_games g 
        ON s.player_id = g.player_id
        AND g.season = s.season
    GROUP BY ALL
),
last_ten AS (
    SELECT
        b.team_abbrev,
        b.player_id AS player_id,
        b.shots_against,
        b.goals_against,
        b.game_date
    FROM starter a 
    JOIN warehouse.fct_goalie_games b 
        ON a.player_id = b.player_id
        AND a.season = b.season
    WHERE b.player_id IS NOT NULL 
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY b.player_id 
        ORDER BY b.game_date DESC
    ) <= 10
)
SELECT 
    game_date,
    ROUND((shots_against - goals_against) / NULLIF(shots_against, 0), 3) AS per_game_save_percentage
FROM last_ten
ORDER BY game_date