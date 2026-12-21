"""Fetch independently. Only display fields reach the kiosk, never feed URLs."""
import csv
import io
import json
import os
import threading
import time
import zipfile
from datetime import datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

import icalendar
import recurring_ical_events
import requests
from google.transit import gtfs_realtime_pb2 as gtfs

LOCAL = ZoneInfo("America/Los_Angeles")


def fetch(url, **params):
    response = requests.get(url, params=params, timeout=(5, 20))
    response.raise_for_status()
    return response.content


def weather(settings):
    raw = json.loads(fetch(
        "https://api.open-meteo.com/v1/forecast",
        latitude=settings["latitude"], longitude=settings["longitude"],
        current="temperature_2m,weather_code",
        hourly="temperature_2m,precipitation_probability,rain,showers",
        forecast_days=2, temperature_unit="fahrenheit",
        timezone=str(LOCAL), timeformat="unixtime",
    ))
    h = raw["hourly"]
    hours = [
        dict(at=t, temp=round(temp), chance=chance or 0, rain=(rain or 0)+(showers or 0))
        for t, temp, chance, rain, showers in zip(
            h["time"], h["temperature_2m"], h["precipitation_probability"],
            h["rain"], h["showers"], strict=True)
    ]
    current = raw["current"]
    return dict(at=current["time"], temp=round(current["temperature_2m"]),
                code=current["weather_code"], hours=hours)


def agenda(content, now):
    cal = icalendar.Calendar.from_ical(content)
    rows = []
    for event in recurring_ical_events.of(cal).between(now, now + timedelta(days=7)):
        if event.get("STATUS") == "CANCELLED":
            continue
        start = event.decoded("DTSTART")
        if not isinstance(start, datetime):
            continue  # All-day entries have no departure time.
        at = int(start.replace(tzinfo=start.tzinfo or LOCAL).timestamp())
        if at >= now.timestamp():
            rows.append(dict(at=at, name=str(event.get("SUMMARY", "Busy"))[:160]))
    return sorted(rows, key=lambda row: row["at"])[:20]


def calendar(settings):
    url = settings["calendar"]
    if not url.startswith("https://calendar.google.com/calendar/ical/"):
        raise ValueError("Expected a Google iCal address")
    return dict(at=int(time.time()), rows=agenda(fetch(url), datetime.now(LOCAL)))


def northbound(data):
    with zipfile.ZipFile(io.BytesIO(data)) as archive, archive.open("trips.txt") as trips:
        return {r["trip_id"]: r["trip_headsign"].split(" / ")[-1]
                for r in csv.DictReader(io.TextIOWrapper(trips, encoding="utf-8-sig"))
                if r["direction_id"] == "0"}


class Bart:
    names = {}
    refresh = 0

    def __call__(self, settings):
        if time.time() >= self.refresh:
            self.refresh = time.time() + 300
            self.names = northbound(fetch("https://www.bart.gov/dev/schedules/google_transit.zip"))
            self.refresh = time.time() + 86400
        feed = gtfs.FeedMessage.FromString(fetch("https://api.bart.gov/gtfsrt/tripupdate.aspx"))
        rows = []
        for entity in feed.entity:
            trip = entity.trip_update
            if trip.trip.trip_id not in self.names:
                continue
            if entity.is_deleted or trip.trip.schedule_relationship == gtfs.TripDescriptor.CANCELED:
                continue
            for stop in trip.stop_time_update:
                if stop.stop_id != settings["platform"] or stop.schedule_relationship != 0:
                    continue
                at = stop.departure.time or stop.arrival.time
                if at:
                    rows.append(dict(at=at, name=self.names[trip.trip.trip_id]))
        return dict(at=feed.header.timestamp, rows=sorted(rows, key=lambda row: row["at"]))


def stamp(value):
    return int(datetime.fromisoformat(value).timestamp())


def predictions(result, route, label):
    delivery = result["ServiceDelivery"]["StopMonitoringDelivery"]
    if isinstance(delivery, list):
        delivery = delivery[0]
    if delivery.get("ErrorCondition"):
        raise ValueError("Stop unavailable")
    rows = []
    for visit in delivery.get("MonitoredStopVisit", []):
        journey = visit["MonitoredVehicleJourney"]
        if str(journey["LineRef"]) != route or journey.get("Monitored") is False:
            continue
        call = journey["MonitoredCall"]
        t = call.get("ExpectedDepartureTime") or call.get("ExpectedArrivalTime")
        if t:
            rows.append(dict(at=stamp(t), name=label))
    return dict(route=route, at=stamp(delivery.get("ResponseTimestamp") or result["ServiceDelivery"]["ResponseTimestamp"]),
                rows=sorted(rows, key=lambda row: row["at"]))


def muni(settings):
    data = fetch("https://api.511.org/transit/StopMonitoring",
                 api_key=settings["token"], agency="SF", stopcode=settings["west"],
                 format="json")
    return predictions(json.loads(data), settings["route"], settings["destination"])


def deployment(_settings):
    marker = Path("/var/lib/pull-deploy/deployed")
    return dict(at=int(marker.stat().st_mtime) if marker.exists() else 0)


def publish(name, period, source, settings):
    directory = Path(os.environ["RUNTIME_DIRECTORY"])
    while True:
        try:
            data = source(settings)
            tmp = directory / (name + ".tmp")
            tmp.write_text(f"window.feeds.{name} = {json.dumps(data, allow_nan=False)};")
            tmp.replace(directory / (name + ".js"))
        except Exception as error:
            # Request exceptions contain credentials. Retain the last successful snapshot.
            print(name, type(error).__name__, flush=True)
        time.sleep(period)


if __name__ == "__main__":
    settings = json.loads((Path(os.environ["CREDENTIALS_DIRECTORY"]) / "settings").read_bytes())
    for job in [
        ("bart", 30, Bart()), ("weather", 600, weather), ("calendar", 300, calendar),
        ("muni", 65, muni),
        ("deployment", 600, deployment),
    ]:
        threading.Thread(target=publish, args=(*job, settings)).start()
