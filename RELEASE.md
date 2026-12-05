# Releasing OpenRoad to TestFlight

Written against the state of the repository on 4 December 2026. Everything in
"Verified" was checked against the code or against Apple's own pages on that
date; everything in "Outstanding" was not done.

## Build requirements

Apple's [upcoming requirements](https://developer.apple.com/support/upcoming-requirements/)
page states that **since 28 April 2026, apps uploaded to App Store Connect
must be built with Xcode 26 or later, using the iOS 26 SDK**.

This machine has **Xcode 16.4 (iOS SDK 18.5)**. An archive from it will be
rejected at upload. Install Xcode 26 before archiving — nothing else here
matters until that is done.

The app's own deployment target is iOS 16.0, which is well inside the separate
"must target iOS 13 or later" rule that came in on 9 September 2026. Building
with a newer SDK does not raise the deployment target.

### Expect a visual pass after the upgrade

An app rebuilt against the iOS 26 SDK adopts that release's design
automatically — materials, tab bars, toolbars and control shapes all change.
The Record screen is the one to look at hardest, because its chrome is layered
over a camera preview and sized by hand:

- `telemetryBar` and `telemetryRail` use `.ultraThinMaterial`
- `controlsColumn` is a fixed 148 points wide, and `chromeInsets` in
  `RecordView` hard-codes 104/148/62/136 to clear it
- the record button, the view menu and Photo-Tap are hand-drawn discs

If the layout needs more time than the first TestFlight build allows,
`UIDesignRequiresCompatibility` set to `YES` in `Info.plist` runs the app in
the previous design for one release cycle. Apple's documentation calls it
temporary and says the system ignores it once you build for iOS 27. Prefer
fixing the layout; use the key only to unblock a build.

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

**Device family** is iPhone only (`TARGETED_DEVICE_FAMILY = 1`), and
`UIRequiredDeviceCapabilities` is `video-camera` and `gps`.

## Review risk, and what to say about it

Two things in this app draw a closer look, and one makes it hard to review at
all.

### Background location

The app declares the `location` background mode and asks for Always
authorization. Apple expects that combination to be justified by the app's
core function, and reviewers reject apps that ask for more than they need.

The justification here is concrete: a survey drive runs for an hour with the
phone in a windscreen mount, and the screen locks. Without Always, iOS
suspends the app and the track simply stops mid-drive. `TrackRecorder` asks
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
> windscreen mount and the screen locked. Always authorization is what keeps
> the GPS track and the accelerometer running during that time; without it the
> track stops when the screen locks. The app requests it only when a recording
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

- **Install Xcode 26.** Nothing can be uploaded until this is done.
- **Apple Developer Program enrolment.** Not enrolled as of the last time this
  came up. Allow for the approval wait.
- **Demo material.** A bundled sample drive was the preferred option; neither
  that nor a demo video exists in the repository yet. Without one the reviewer
  sees an app that does nothing.
- **Version and build numbers.** Still `1.0` / `1`. The build number must rise
  with every upload.
- **A device pass after the Xcode 26 upgrade**, especially the Record screen
  in landscape, which has never been exercised on a real phone.
- **Screenshots and the App Store Connect listing** — required even for an
  external TestFlight build's beta review.
