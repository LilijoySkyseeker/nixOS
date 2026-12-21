pkgs:
pkgs.python3.withPackages (p: [
  p.gtfs-realtime-bindings
  p.recurring-ical-events
  p.requests
])
