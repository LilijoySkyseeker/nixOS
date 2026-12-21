import io
import zipfile
from unittest.mock import patch
from data import Bart, gtfs, publish
import unittest
from datetime import datetime
from data import LOCAL, agenda, predictions


class Feeds(unittest.TestCase):
    def test_agenda(self):
        events = b"""BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:one
SUMMARY:Meeting
DTSTART;TZID=America/Los_Angeles:20261219T090000
DTEND;TZID=America/Los_Angeles:20261219T100000
RRULE:FREQ=DAILY;COUNT=2
END:VEVENT
BEGIN:VEVENT
UID:two
DTSTART;VALUE=DATE:20261220
END:VEVENT
END:VCALENDAR"""
        now = datetime(2026, 12, 20, 8, tzinfo=LOCAL)
        self.assertEqual(agenda(events, now), [{"name":"Meeting","at":now.timestamp()+3600}])

    def test_bus(self):
        visit = {"MonitoredVehicleJourney": {
            "LineRef": "42", "MonitoredCall": {"ExpectedArrivalTime": "2026-12-20T16:01:00Z"}
        }}
        delivery = {"ResponseTimestamp": "2026-12-20T16:00:00Z", "MonitoredStopVisit": [visit]}
        result = predictions({"ServiceDelivery":{"StopMonitoringDelivery":delivery}}, "42", "West")
        self.assertEqual(result["rows"], [{"at":result["at"]+60,"name":"West"}])

    def test_direction_on_shared_platform(self):
        schedule = io.BytesIO()
        with zipfile.ZipFile(schedule, "w") as z:
            z.writestr("trips.txt", "trip_id,trip_headsign,direction_id\n1,SF / Antioch,0\n2,SFO,1\n")
        feed = gtfs.FeedMessage()
        feed.header.gtfs_realtime_version = "1.0"
        for key in ["1", "2", "unknown"]:
            trip = feed.entity.add(id=key).trip_update
            trip.trip.trip_id = key
            trip.stop_time_update.add(stop_id="station").departure.time = 1000
        with patch("data.fetch", side_effect=[schedule.getvalue(), feed.SerializeToString()]):
            self.assertEqual(Bart()({"platform": "station"})["rows"], [{"at":1000,"name":"Antioch"}])

    def test_error_does_not_print_url(self):
        def failing(_settings):
            raise ValueError("private URL")
        with patch.dict("os.environ", RUNTIME_DIRECTORY="/unused"), \
                patch("data.time.sleep", side_effect=StopIteration), \
                patch("builtins.print") as log, self.assertRaises(StopIteration):
            publish("calendar", 300, failing, {})
        log.assert_called_once_with("calendar", "ValueError", flush=True)
