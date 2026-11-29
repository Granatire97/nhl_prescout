{{ config(severity='error') }}
WITH unit_player_toi AS (
    SELECT u.game_id, t.player_id, u.unit_type, sum(u.toi_seconds) AS unit_toi
    FROM {{ ref("fct_unit_games") }} u, 
         unnest(u.unit_players) AS t(player_id)
    WHERE u.unit_type IN ('F3', 'D2')
    GROUP BY ALL
)
SELECT upt.*, p.toi_5v5_seconds
FROM unit_player_toi upt
JOIN {{ ref("fct_player_games") }} p
    ON p.game_id = upt.game_id AND p.player_id = upt.player_id
WHERE upt.unit_toi > p.toi_5v5_seconds + 1