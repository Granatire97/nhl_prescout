from pathlib import Path
ROOT = Path(__file__).resolve().parent.parent

# Everything excluding shift charts
BASE_URL = "https://api-web.nhle.com"
SCHEDULE_ENDPOINT = "/v1/club-schedule-season/{team}/{season}"
PBP_ENDPOINT = "/v1/gamecenter/{game_id}/play-by-play"
BOXSCORE_ENDPOINT = "/v1/gamecenter/{game_id}/boxscore"
ROSTER_ENDPOINT = "/v1/roster/{team}/{season}"

# Shift Charts Information
BASE_REST_URL = "https://api.nhle.com/stats/rest"
SHIFTCHART_ENDPOINT = "/en/shiftcharts?cayenneExp=gameId={game_id}"

# Standings
STANDINGS_ENDPOINT = "/v1/standings/{date}"

# Duckdb Warehouse
DB_PATH = ROOT / "data" / "pre_scout_warehouse.duckdb"

# SCHEMA JSON
SCHEMA_PATH = ROOT / "pipeline" / "reporting" / "prescout.schema.json"

# REPORT JSON
REPORT_JSON = ROOT / "app" / "public" / "data" / "latest.json"

# GAME JSON
GAME_JSON = ROOT / "app" / "public" / "data" 

# Archive 
ARCHIVE_DIR = ROOT / "app" / "public" / "data" / "archive"