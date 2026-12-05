# OpenRoad privacy policy

Last updated: December 2026

OpenRoad is a survey tool that records a drive on your iPhone and pulls out
photographs of traffic signals, signs, transit stops and rough pavement. This
page explains what the app does with your information. The short version: it
all stays on your phone unless you choose to share it.

## What OpenRoad collects

Nothing is collected by the developer. OpenRoad has no server, no account, no
analytics, no advertising and no third-party SDKs.

## What the app uses on your device

While you record a drive, OpenRoad uses:

- **Camera**, to record video of the road ahead. No audio is recorded.
- **Location**, to record the GPS track of the drive. If you allow location
  "Always", the track keeps recording when the screen is off or you switch
  apps; video recording still stops when the app leaves the screen.
- **Motion sensors**, to find rough pavement and harsh braking or
  acceleration.
- **Photo library (add only)**, to save the images it produces, only when you
  ask it to. OpenRoad cannot read your existing photos.

The video, GPS tracks, sensor traces, extracted photos and reports are stored
in the app's own storage on your device. You can delete any of them in the
app, and deleting the app deletes them all.

## When information leaves your device

Only in these cases:

- **When you export.** Photo bundles, PDFs, GeoJSON files and other exports go
  wherever you send them with the iOS share sheet or Files app. Exported
  photos can include the location they were taken (EXIF), which you can turn
  off in Settings.
- **When you download a data feed.** If you type in the web address of a GTSS,
  GTFS, GBFS or CSV feed, the app downloads it from that address. The server
  hosting the feed sees an ordinary web request from your device.
- **Maps.** Maps are drawn with Apple MapKit, which requests map tiles from
  Apple. Apple's privacy policy applies to that.

## Children

OpenRoad is not directed at children and collects no information from anyone.

## Changes

If this policy changes, the new version will be posted at this address with a
new date.

## Contact

Questions about privacy: open an issue at
https://github.com/redmond2742/OpenRoad_iOS/issues
