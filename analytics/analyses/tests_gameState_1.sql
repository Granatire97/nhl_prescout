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
),
game_scores AS (
    SELECT
        t.*,
        SUM(CASE WHEN t.event_team_abbrev = t.home_team_abbrev AND t.type_desc_key = 'goal' THEN 1 ELSE 0 END) OVER (
        PARTITION BY t.game_id
        ORDER BY t.sort_order
        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        ) AS home_score,
        SUM(CASE WHEN t.event_team_abbrev = t.away_team_abbrev AND t.type_desc_key = 'goal' THEN 1 ELSE 0 END) OVER (
        PARTITION BY t.game_id
        ORDER BY t.sort_order
        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        ) AS away_score
    FROM team_events t
),
duration AS (
    SELECT 
        *,
        coalesce(LEAD(event_game_seconds) OVER (PARTITION BY game_id ORDER BY sort_order) - event_game_seconds, 0) AS duration
    FROM game_scores
),
score_state AS (
    SELECT 
        *,
        CASE 
            WHEN home_score = away_score THEN 'Tied' 
            WHEN team_abbrev = home_team_abbrev AND home_score < away_score THEN 'Trailing'
            WHEN team_abbrev = home_team_abbrev AND home_score > away_score THEN 'Leading'
            WHEN team_abbrev = away_team_abbrev AND home_score < away_score THEN 'Leading'
            WHEN team_abbrev = away_team_abbrev AND home_score > away_score THEN 'Trailing'
        END AS state
    FROM duration 
),
calcs AS (
    SELECT 
        e.state,
        COUNT(*) FILTER (WHERE (e.event_team_abbrev = e.team_abbrev AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_for,
        COUNT(*) FILTER (WHERE (e.event_team_abbrev <> e.team_abbrev AND (e.type_desc_key = 'shot-on-goal' OR e.type_desc_key = 'missed-shot' OR e.type_desc_key = 'blocked-shot' OR e.type_desc_key = 'goal'))) AS corsi_against,
        SUM(e.duration)::BIGINT AS seconds
    FROM score_state e
    WHERE skater_state = '5v5'
    GROUP BY state
)
SELECT 
    state,
    (seconds / 60)::INTEGER AS minutes, 
    corsi_for, 
    corsi_against,
    ROUND((corsi_for * 3600) / seconds, 1) AS for_per_60,
    ROUND((corsi_against * 3600) / seconds, 1) AS against_per_60
FROM calcs
