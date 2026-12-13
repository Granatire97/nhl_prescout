from dagster import Definitions
from dagster_dbt import DbtCliResource
from pipeline.dbt_assets import dbt_project
from pipeline.schedules import build_assets_and_jobs, build_schedule
from pipeline.checks import freshness_check, row_count, shift_coverage
from pipeline.sensors import discord_alert

all_assets, all_assets_job = build_assets_and_jobs()
job_schedule = build_schedule(all_assets_job)

defs = Definitions(
    assets = all_assets,
    resources={"dbt": DbtCliResource(project_dir=dbt_project)},
    jobs=[all_assets_job],
    schedules=[job_schedule],
    asset_checks=[freshness_check, row_count, shift_coverage],
    sensors=[discord_alert]
)