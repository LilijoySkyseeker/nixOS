function fresh(feed, now, age) {
  return feed && feed.at <= now + 60 && now - feed.at <= age;
}

// Open-Meteo labels accumulated rainfall by the end of the preceding hour.
function remaining(hours, now) {
  const day = new Date(now * 1000).toDateString();
  return hours.filter(h => h.at > now && new Date((h.at - 1) * 1000).toDateString() === day);
}

function choose(feeds, now, manual) {
  if (manual && now - manual.at < 3600 && now >= manual.at) return manual.pane;
  if (fresh(feeds.calendar, now, 900) &&
      feeds.calendar.rows.some(e => e.at >= now && e.at <= now + 10800)) return "Calendar";
  if (fresh(feeds.weather, now, 3600) &&
      remaining(feeds.weather.hours, now).some(h => h.rain > 0)) return "Weather";
  return "Transit";
}

if (typeof module !== "undefined") module.exports = {choose, fresh};
