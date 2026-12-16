# Releasing OpenRoad to TestFlight

Written on 4 December 2026 and brought up to date on 7 December, when the app
gained iPad support and this machine moved to Xcode 27. Everything in
"Verified" was checked against the code or against Apple's own pages; everything
in "Outstanding" was not done.

## Build requirements

Apple's [upcoming requirements](https://developer.apple.com/support/upcoming-requirements/)
page states that **since 28 April 2026, apps uploaded to App Store Connect
must be built with Xcode 26 or later, using the iOS 26 SDK**.

This machine now has **Xcode 27.2**, which meets that requirement. The app
builds clean against the iOS 27 SDK.

The app's own deployment target is iOS 16.0, which is well inside the separate
"must target iOS 13 or later" rule that came in on 9 September 2026. Building
with a newer SDK does not raise the deployment target.

### The current design is not optional

An app built with the current SDK adopts the system design automatically —
materials, toolbars, control shapes, and on iPad a tab bar that floats across
the top of the screen instead of sitting along the bottom.

There is no longer a way to defer that. `UIDesignRequiresCompatibility` ran an
app in the previous design for one cycle, but Apple's documentation says the
system ignores it for anything built for iOS 27 or later, which is what this
machine builds. The layout has to be right as it is.

The Record screen is the one to check on a device, because its chrome is drawn
by hand over a camera preview. Its sizes are no longer fixed: they come from
`ScreenLayout`, measured from the window, and the diagram's insets are measured
from the chrome that is actually drawn rather than matched to a phone by eye.

## Verified

**The privacy manifest matches the code.** `SSOSS/PrivacyInfo.xcprivacy`
declares four required-reason API categories, and a sweep of the source found
exactly those four uses and no others:

| Category | Reason | Where |
|---|---|---|
| `UserDefaults` | CA92.1 | `AppSettings`, `FeedStore` |
| `DiskSpace` | E174.1, 85F4.1 | `RecordingStore` |
| `SystemBootTime` | 35F9.1 | `MotionRecorder` |
| `FileTimestamp` | DDA9.1, C617.1 | photo dates, export zip entries |

`SystemBootTime` was the one missing, and it would have drawn an ITMS-91053
"missing API declaration" email on the first upload. `MotionRecorder` reads
`ProcessInfo.processInfo.systemUptime` once per drive, because Core Motion
stamps each sample with seconds since boot and those have to become wall-clock
instants to line up with the GPS track and the video.

Reason 35F9.1 forbids sending the boot time or anything derived from it off
the device. Nothing does: there is no backend, no analytics and no third-party
SDK. The only derived values are the timestamps inside each drive's own
`motion.csv`, which stay in the app container unless the person exports their
own file by hand.

The manifest is in the Copy Bundle Resources phase and was confirmed present
in a built `OpenRoad.app`. A declaration that does not ship does nothing.

**Export compliance** is answered in `Info.plist`:
`ITSAppUsesNonExemptEncryption` is `false`. The app does no cryptography of
its own and makes no network requests except downloading a feed from a URL the
person typed in.

**Purpose strings** are present for camera, location (both when-in-use and
always), motion and photo-library-add, and each says what the data is for and
that it stays on the device.

**Device family** is iPhone and iPad (`TARGETED_DEVICE_FAMILY = "1,2"`).
iPad supports all four orientations; iPhone keeps its three, since Face ID
phones do not rotate upside down.

`UIRequiredDeviceCapabilities` is `video-camera` and `location-services`, not
`gps`, so the app installs on Wi-Fi-only iPads as well as cellular ones. The
iPad is mainly for reviewing and processing drives, and App Review often tests
on a Wi-Fi iPad. Those have no GNSS receiver, only a coarse location from nearby
networks, so a drive recorded on one has a rough track; the Record screen's GPS
readout shows the warning colour when the fix is coarser than 65 feet.

This cannot be tightened later. The App Store refuses an update that adds a
required capability which would drop devices the app already installs on, so
`gps` cannot go back on the list after the first release.

## Review risk, and what to say about it

Two things in this app draw a closer look, and one makes it hard to review at
all.

### Background location

The app declares the `location` background mode and asks for Always
authorization. Apple expects that combination to be justified by the app's
core function, and reviewers reject apps that ask for more than they need.

The justification here is concrete: a survey drive runs for an hour with the
phone in a windscreen mount. The screen is kept on while a drive is recording,
but a press of the power button, a phone call or another app still takes
OpenRoad off screen. Without Always, iOS suspends the app and the track simply
stops mid-drive. (The camera pauses whenever the screen is locked — iOS allows
nothing else — and filming resumes on unlock.) `TrackRecorder` asks
for the upgrade at the moment it becomes relevant — when Record is pressed,
not at launch — and `showsBackgroundLocationIndicator` is `true`, so the
status bar says when it is running.

Worth stating plainly in the notes: location is **not** collected when the app
is not recording, nothing is uploaded, and declining Always leaves the app
fully working for as long as it is on screen.

### Filming while driving

The app's purpose is to record video of the road from a moving vehicle.
Reviewers have no way to do that, and an app that appears to encourage phone
use while driving invites questions.

What is true and worth saying: the phone is in a windscreen mount, the driver
does not interact with it while moving, recording is one tap before setting
off and one tap afterwards, and the hardware volume button exists precisely so
a mark can be made without looking at the screen.

### The reviewer cannot drive

This is the real problem. Open the app stationary and the camera shows a
parked view, the track is one point, and nothing the app is for can happen.

### Notes for App Review

Paste this into the "Notes for the reviewer" field, adjusting the last
paragraph once the demo material is decided:

> OpenRoad is a tool for traffic engineers. It records video and a GPS track
> from a vehicle to find the point at which each traffic signal becomes
> visible on its approach — a sight-distance study that is otherwise done with
> a tape measure and two people.
>
> Background location: a survey drive lasts up to an hour with the phone in a
> windscreen mount. The app keeps the screen on while recording, but if the
> screen is locked or another app comes forward, Always authorization is what
> keeps the GPS track and the accelerometer running; without it the track
> stops when the screen locks. Video pauses while locked and resumes on unlock. The app requests it only when a recording
> starts, never at launch, and the iOS background-location indicator is left
> switched on. Nothing is uploaded: video, tracks and photographs stay in the
> app's container until the person exports them by hand. There is no account,
> no backend and no analytics.
>
> Camera: the phone is mounted on the windscreen and is not handled while the
> vehicle is moving. Recording is started before setting off and stopped
> afterwards. A drive can also be recorded as GPS only, with the camera
> switched off entirely.
>
> To review without driving: [a sample drive is included under Library →
> <name> / a demo video is at <link>], which shows a complete recording and
> the sight-distance images it produced.

## Outstanding

- **Apple Developer Program enrolment.** Not enrolled as of the last time this
  came up. Allow for the approval wait.
- **Demo material.** A bundled sample drive was the preferred option; neither
  that nor a demo video exists in the repository yet. Without one the reviewer
  sees an app that does nothing.
- **Version and build numbers.** Still `1.0` / `1`. The build number must rise
  with every upload.
- **A device pass on a phone and an iPad**, especially the Record screen in
  landscape. In the simulator, iPad landscape was checked on 7 December: the
  telemetry rail and control column appear, and rotating back restores portrait.
  It has not been run on real hardware, where the camera preview sits behind the
  chrome.
- **Screenshots and the App Store Connect listing** (draft copy below) — required even for an
  external TestFlight build's beta review. Supporting iPad means iPad
  screenshots as well as iPhone ones.
- **Expect review on an iPad.** An app that declares iPad support can be
  reviewed on one, so the notes for the reviewer should hold for both. The
  sample drive or demo video covers this as long as it is not iPhone-specific.

## Uploading from Xcode

Bump `CURRENT_PROJECT_VERSION` before every upload after the first.

For a single developer with a Mac this is the simplest route; no API keys or CI.

1. Open `SSOSS.xcodeproj` in Xcode 26 or later (27.2 here). Select the **OpenRoad** target >
   Signing & Capabilities and confirm the team.
2. Choose **Any iOS Device (arm64)** as the run destination.
3. **Product > Archive.**
4. In the Organizer, select the archive > **Distribute App > App Store
   Connect > Upload**. Keep the defaults (upload symbols, manage version and
   build number off).
5. The build appears in App Store Connect > TestFlight after processing
   (usually 10 to 30 minutes). Internal testers can install it right away;
   external testers need a short Beta App Review first.

Later, Xcode Cloud (included with the developer membership) can archive and
upload to TestFlight on every push to a branch, with no extra files in this
repo.

## App Store Connect setup

- **App record:** My Apps > + > New App. Platform iOS, bundle ID
  `com.redmond.ssoss`, SKU e.g. `openroad-ios`.
- **Category:** Productivity (primary), Navigation (secondary).
- **Privacy Policy URL:** https://github.com/redmond2742/OpenRoad_iOS/blob/main/PRIVACY.md
  once this is merged, or the same text on gtss.dev.
- **Support URL:** https://github.com/redmond2742/OpenRoad_iOS/issues or a
  page on gtss.dev.
- **Price:** Free.
- **Age rating:** answer None to every content question; result 4+.
- **Screenshots:** iPhone 6.9" (1320 x 2868) or 6.5" (1284 x 2778), at least
  one, up to ten. Take them on a phone with a real drive loaded; check none
  shows a home address or a recognisable private location.
- **iPad screenshots:** required now the app supports iPad. 13" (2064 x 2752
  or 2048 x 2732), at least one. A landscape Record screen and a processed
  drive in the Library show the iPad layout best.

## Listing copy (draft)

**Name** (30 max): `OpenRoad: Road Survey`
If "OpenRoad" alone is free when creating the record, it can be used instead.

**Subtitle** (30 max): `Signal, sign & pavement survey`

**Promotional text** (170 max):
Turn any drive into a survey. Mount your iPhone, drive the route, and OpenRoad
pulls out a photo of every signal, sign and stop from the distance that matters.

**Description:**

OpenRoad turns an ordinary drive into a traffic signal, sign and pavement
survey.

Mount your iPhone on the windscreen and drive. OpenRoad records video, GPS and
the accelerometer together. Afterwards it reads the footage against the open
data your agency already publishes and cuts out exactly the frames that
matter, so fieldwork becomes one drive instead of a stop-and-photograph round.

WHAT IT FINDS
• Signal sight distance: a photo of each signal from the distance a driver at
  the posted speed needs to see it, using the CA-MUTCD table.
• Rough pavement: the accelerometer flags stretches that shake the car and
  pulls a frame from just before each one.
• Roadside assets: signs, markings or anything on a CSV you supply,
  photographed from the direction you choose.
• Transit stops: every stop in a GTFS feed, from the side a rider approaches.
  GBFS does the same for docked bike share.
• Anything else: press the volume button or tap the screen while driving to
  mark a spot, and use that log as the input for the next pass.

OPEN DATA IN, OPEN DATA OUT
Load a GTSS signal feed, a GTFS transit feed or a CSV of assets. Tag results
in your own vocabulary and export a photo bundle, a PDF report or GeoJSON for
your GIS.

PRIVATE BY DESIGN
Everything stays on your phone. No account, no server, no analytics, no ads.
Video, tracks and photos leave only when you export them.

THE FOOTAGE STAYS CLEAN
Labels are drawn on the extracted photos, never on the video, so the original
recording remains the evidence. If you want the date and time on the footage
itself, switch on the video timestamp: it is added after the drive, as a copy
or in place of the original, whichever you choose. Delete the video to free
space and the dated findings stay.

OpenRoad is a survey tool. Mount the phone before you drive, set it up while
parked, and keep your attention on the road. Its signal colour reading is a
measurement instrument for later review, off by default, and is not a driving
aid.

The screen stays on while a drive is recording. Background location: if you
allow it, OpenRoad keeps recording the GPS track when the screen is off during
a drive. This uses more battery. Video pauses while the screen is locked and
picks up again when you unlock.

**Keywords** (100 characters max, comma separated, no space after commas):
`traffic,signal,sight distance,GTFS,GTSS,pavement,survey,dashcam,GIS,engineering,MUTCD,transit,road`

## App Privacy answers

In App Store Connect > App Privacy, answer **"No, we do not collect data from
this app."** This gives the "Data Not Collected" label. It is accurate
because:

- Apple defines "collect" as transmitting data off the device in a way the
  developer or its partners can access. OpenRoad has no backend, analytics or
  third-party SDKs.
- Location, video and motion are processed and stored only on the device.
- Exports are initiated by the user and go where they choose, which is not
  collection.
- Feed downloads go to a server the user typed in, not one the developer runs.

If a crash reporter, analytics or any server is added later, these answers
must change before that build ships.
