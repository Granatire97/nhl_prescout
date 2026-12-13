import dagster as dg
import os
import json
import urllib.request


@dg.run_failure_sensor(default_status=dg.DefaultSensorStatus.RUNNING)
def discord_alert(context: dg.RunFailureSensorContext):
    discord_url = os.environ.get("ALERT_WEBHOOK_URL")

    if not discord_url:
        return context.log.warning("Discord link does not exist.")

    message = (
        f"Job {context.dagster_run.job_name} failed\n"
        f"Run: {context.dagster_run.run_id}\n"
        f"Error: {context.failure_event.message}"
    )

    payload = json.dumps({"content": message[:1500]}).encode("utf-8")
    req = urllib.request.Request(
        discord_url,
        data=payload,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "dagster-run-failure-sensor/1.0",
        },
        method="POST",
    )

    with urllib.request.urlopen(req, timeout=10) as resp:
        context.log.info(f"Sent Discord alert (HTTP {resp.status})")