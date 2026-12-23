import dagster as dg 
from dagster import load_assets_from_modules
from pipeline.ingestion import schedule, pbp, boxscore, shifts, manifest, load_raw
from pipeline.dbt_assets import nhl_prescout_dbt_assets
from pipeline.reporting.assets import report_asset as prescout_report, publish_report

def build_assets_and_jobs():
    ingestion_assets = load_assets_from_modules([schedule, pbp, boxscore, shifts, manifest, load_raw])
    all_assets = [*ingestion_assets, prescout_report, publish_report, nhl_prescout_dbt_assets]

    all_assets_job = dg.define_asset_job(name="all_assets_job", selection=all_assets)

    return all_assets, all_assets_job

def build_schedule(job) -> dg.ScheduleDefinition:
    daily_schedule = dg.ScheduleDefinition(
        name="daily_job_schedule",
        job=job,
        cron_schedule="0 3 * * *", 
        execution_timezone="America/New_York",
        default_status=dg.DefaultScheduleStatus.RUNNING
    )
    return daily_schedule
