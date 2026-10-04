# Test fixtures

These files pin the Swift port to the Python implementation it was translated
from. When a fixture and the Swift disagree, one of the two implementations has
drifted — that is the whole point of keeping them here.

## Regenerating

Everything below is produced from the SSOSS Python repo at
`~/Documents/Projects/SSOSS_Refactor/SSOSS`, with its virtualenv at `.env`.

### `GeoTests` reference values

Distances come from geopy and courses from gpxpy, which are the libraries the
Python core stands in for:

```bash
.env/bin/python -c "
import geopy.distance as gd, gpxpy.geo as gg
for a,b,c,d in [(37.90498527081952,-122.0657067492355,37.904,-122.0657067492355),
                (0,0,0,1),
                (37.9040,-122.0660,37.90445,-122.06555)]:
    print(f'feet={gd.distance((a,b),(c,d)).ft:.4f}  course={gg.get_course(a,b,c,d):.4f}')"
```

### `gtss-sample.zip`

A two-signal GTSS feed: signal 1 (Oakland Blvd at Ygnacio Valley Road) and
signal 2 (California Blvd at Ygnacio Valley Road), taken verbatim from the
Walnut Creek export. Signal 2 is the same intersection as row 1 of the desktop
tool's `csv_templates/intersection_template.csv`, which is what makes it useful
as a cross-format check.

### `drive.gpx`, `decel.gpx` and their `*-sightings.json`

Synthetic drives north through the Walnut Creek feed — one at a constant 35 mph,
one decelerating — and the sightings the Python produces for each. Generated
with:

```bash
PYTHONPATH=src .env/bin/python -m ssoss.ssoss_cli \
    -gtss gtss-export-2026-08-11.zip -gpx drive.gpx \
    --sightings-json drive-sightings.json
```

The Swift `SightingEngine` must reproduce these exactly: same intersections,
same legs, same timestamps.

## county-connection-gtfs.zip

A trimmed GTFS feed, cut from County Connection's published
`https://countyconnection.com/GTFS/google_transit.zip` (1.9 MB, 1,220 stops).

Kept: four trips — two westbound and two eastbound along Buchanan Rd — the
stops they call at, one `location_type=1` station to prove stations are
excluded, and `agency.txt`. `shapes.txt`, `trips.txt` and the calendar files are
dropped because the reader does not consult them.

The point of the cut is `stop_id` 431 and 432, which sit on Buchanan Rd facing
opposite ways. Recovering opposed bearings for those two is the whole reason the
reader parses `stop_times.txt` at all.

Regenerating: take the published feed, keep two trips serving each of 431 and
432, then every stop those trips call at. Against the full feed the reader
resolves 1,203 of 1,220 stops in 0.75 s on an M-series Mac; the 17 it leaves
undirected are poles served in both directions.
