{{ config(severity='error') }}
SELECT 
    t.slot_corsi_for AS scf,
    t.slot_corsi_against AS sca, 
    t.corsi_for AS cf,
    t.corsi_against AS ca
FROM {{ ref("fct_team_game_strength") }} t
WHERE scf + sca > cf + ca