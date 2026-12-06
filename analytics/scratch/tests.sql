SELECT
    game_id, 
    event_team_abbrev,
    opponent,
    COUNT(*) FILTER (WHERE type_desc_key = 'faceoff') AS faceoff_wins,
    COUNT(*) FILTER (WHERE type_desc_key = 'faceoff' AND (details->>'zoneCode') = 'O') AS faceoff_oz_wins,
    COUNT(*) FILTER (WHERE type_desc_key = 'faceoff' AND (details->>'zoneCode') = 'D') AS faceoff_dz_wins,
    COUNT(*) FILTER (WHERE type_desc_key = 'faceoff' AND (details->>'zoneCode') = 'N') AS faceoff_nz_wins,
FROM {{ref("fct_events")}}
WHERE event_team_abbrev IS NOT NULL 
GROUP BY ALL 
