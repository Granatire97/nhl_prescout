import subprocess 
import dagster as dg
from pipeline.reporting.generate_prescout import write_report
from pipeline.dbt_assets import nhl_prescout_dbt_assets

# team config
class TeamConfig(dg.Config):
    team: str = "DET"

# Reports Asset
@dg.asset(deps=[nhl_prescout_dbt_assets])
def report_asset(context: dg.AssetExecutionContext, config: TeamConfig) -> dg.MaterializeResult:

    context.log.info(f"Generating prescout report for team: {config.team}")
    results = write_report(config.team)

    return dg.MaterializeResult(
        metadata={
            "opponent": results["opponent"],
            "gameDate": results["gameDate"],
            "filename": results["filename"],
            "dataThroughDate": results["dataThroughDate"]
        }
    )

@dg.asset(deps=[report_asset])
def publish_report(context: dg.AssetExecutionContext) -> None:
    subprocess.run(
    'git add app/public/data && (git diff --cached --quiet || (git commit -m "report: nightly" && git push))',
    shell=True, check=True,
)
