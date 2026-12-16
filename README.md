# OpenRoad

<p align="center">
  <img src="docs/images/openroad-iphone-recording.png"
       alt="OpenRoad recording a drive on iPhone: live time, speed, GPS accuracy, points and battery down the left, a map of upcoming signals and assets with the distance to the next one, and the record and tap-to-mark buttons on the right"
       width="720">
</p>

**Turn any drive into a signal, sign and pavement survey.**

OpenRoad is an iPhone and iPad app for traffic engineers, transit agencies and
public-works crews who need to know what the road actually looks like. Mount the
phone on the windscreen, press record and drive your normal route. While you
drive, the screen shows the clock, your speed, GPS accuracy and battery. It also
shows a map of every signal, stop and asset still to come, counting down the
distance to the next one, and a single tap marks anything the data doesn't know
about yet. When you get back, OpenRoad turns that one drive into a set of dated,
geotagged photos of exactly the things you were sent to check.

A phone in a windscreen mount records what the driver already sees. Afterwards,
OpenRoad reads that footage against the GPS track, the accelerometer trace and
the open data an agency already publishes, and cuts out the exact frames that
matter — so the fieldwork is a drive rather than a stop-and-photograph round.

No special vehicle, no second operator, no proprietary format. The findings
outlive the footage: the video can be deleted to reclaim the phone and the
dated record of what was seen stays.

## What it looks for

| | |
|---|---|
| **Signal sight distance** | A photo of each signal from the distance a driver at the posted speed needs to see it, using the CA-MUTCD table. |
| **Rough pavement** | The accelerometer watches for stretches that shake the car, and a frame is pulled from just before each one. |
| **Roadside assets** | Signs, markings and anything else on a CSV you supply, photographed from the direction you say to approach it. |
| **Transit stops** | Every stop in a GTFS feed, photographed from the side a rider approaches it. GBFS does the same for docked bike share. |
| **Anything unlisted** | Tap the screen while driving and OpenRoad logs where you were and which way you were facing. That log goes straight back in as the input file for the next pass. |

It can also read the signal's colour from the camera at 10 Hz and write a log
per junction, so what the street displayed can be laid beside what the
controller reported. That is a measurement instrument, not a driving aid — it
is off by default and must not be relied on to drive.

## How it works

1. **Load what to look for** — a [GTSS](https://www.gtss.dev) feed of an
   agency's signals, a [GTFS](https://gtfs.org) transit feed, a CSV of assets,
   or all of them. Stored on the device, so a drive is processed offline.
2. **Drive and record** — camera, GPS and accelerometer run together against
   one clock. Nothing is analysed while driving; the phone's job is to capture
   cleanly. The screen stays on for the whole drive. If it is locked anyway,
   iOS pauses the camera while the GPS keeps going; filming picks up again on
   unlock, and the pieces are joined into one video with the locked stretch
   kept as a gap, so every frame stays in sync with the track.
3. **Process** — the track is matched against everything loaded, and the frame
   at the right distance from each target is cut out of the video.
4. **Tag and export** — swipe through what came back, tag it in your own
   vocabulary, and export a photo bundle, a PDF or GeoJSON for a GIS.
5. **Share for review** — a photo bundle is one zip holding the photos, their
   tags, the drive tracks as GPX and a small web page. Open it in OpenRoad on
   another iPhone or iPad (it lands under Process → Bundles → Received, apart
   from that device's own drives), or unzip it on a computer and open
   `index.html` in any browser to see everything on a map, filter by tag and
   page through the photos. Nothing is uploaded anywhere.

Labels are drawn onto the extracted photos, not onto the footage, so by default
the video stays the clean evidence everything was cut from. If you want the
date and time on the footage itself, switch on the timestamp in Settings →
Video recording. It is added after each drive stops, in the corner and size you
choose, and you decide whether it replaces the original or is saved as a
separate copy. Any earlier drive can be stamped the same way from the Library.

## Privacy

Everything stays on the device. There is no backend, no account, no analytics
and no third-party SDK. The only outbound requests are downloading a feed from
a URL you type in, and Apple's own MapKit drawing maps. Video, tracks and
photographs leave only when you export them yourself.

## Building

Requires Xcode 26 or later (App Store Connect only accepts builds made with
the iOS 26 SDK) and an iPhone running iOS 16.0 or later. The app
needs the rear camera and a GPS fix, so the simulator can show the interface
but cannot record a drive.

```
open SSOSS.xcodeproj
```

`SSOSSKit` is a local Swift package holding the pure logic — geometry, feed
parsing, sight-distance maths, export formats. It has no dependencies, builds
on macOS, and carries the test suite:

```
cd SSOSSKit && swift test
```

Set `DEVELOPMENT_TEAM` to your own in the target's signing settings; the value
committed here is the author's.

## Status

Not yet on the App Store. Version 1.0, in preparation for TestFlight.

## Licence

MIT — see [LICENSE](LICENSE).
