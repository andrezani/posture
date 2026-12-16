# Posture

A macOS menu bar app that notices when you slouch, using the Mac's camera and your AirPods.

![The panel: posture score, blinks, live readings and the day so far](docs/panel.png)

- Nudges you with a sound and a glow, and can slowly blur the screen until you sit up
- Counts your blinks and asks for an eye rest every 20 minutes
- Guides neck stretches, warns before your usual slouch, and stays quiet during deep work and calls
- Locks the Mac and pauses the music when you walk away
- Works with several monitors, a standing desk and a moving laptop lid

Needs macOS 14 or later. This is a hobby project, not a medical device.

## Install

There is no download yet, so build it: you need Xcode and
[XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
scripts/build.sh
scripts/install.sh
```

That puts Posture in `~/Applications` and starts it. Allow the camera, and Motion if you wear AirPods.

## Privacy

Camera frames are analysed on the Mac and dropped. Nothing is saved from them but numbers, and the app
makes no network connections. The daily statistics, including which apps were in front while your hands
were on your face, stay on the Mac.

## How it sees you

It uses two sensors, together or alone:

- **Mac camera**: your head measured against your own shoulders (neck length for slumping, head
  size for a head pushed forward), the angle of your shoulders, and how close you are to the
  screen. Frames are analysed on the Mac with Vision and dropped; nothing is saved or sent.
- **AirPods** with motion sensors (Pro, Max, 3rd generation and later): head tilt forward and
  sideways, and whether you are walking.

## Use

1. Open the panel from the menu bar icon.
2. Sit the way you want to sit and press **Calibrate**. Hold still for four seconds.
3. Carry on working. If you stay past a limit for longer than the "Nudge after" time, a sound
   plays through the current output (your AirPods when they are in), the screen edges glow for a
   moment and the menu bar figure bends and turns red.

The panel shows a figure that bends the way you do, a posture score, each live signal against its
limit, a timeline of today in 15-minute slots and the last seven days. Settings are behind the gear.

You should rarely need to calibrate again. The measurements against your shoulders do not change
when the laptop moves or the AirPods go back in, so while they say you are sitting well the app
re-zeroes everything else on its own: AirPods that were taken out and put back, a sensor that was
not there when you calibrated, a screen that moved. Those anchors are never adjusted, so a slow
slide into a slouch is not learned.

Other things it knows:

- AirPods lying on the desk (perfectly still, or at an angle no neck holds) are ignored.
- A face turned well away from the screen is not judged by the camera.
- Walking with the AirPods in is not judged, and counts as a break.
- After 45 minutes at the desk without a break it reminds you to stand up (a different sound and a
  blue glow). Two minutes away or twenty seconds of walking is a break. The time is in Settings.
- Once there is enough history, the panel shows patterns: the hour you slump most, your most common
  issue, this week against last.

The camera is off while tracking is paused and while the screen is locked or asleep.

## Build

`swift test` runs the unit tests. `build.sh` makes a Release build in `build/`. `install.sh` copies it to `~/Applications` and starts it.
`CONFIGURATION=Debug scripts/build.sh` makes a Debug build.

By default the app is signed for your Mac only, and macOS may ask for the camera again after each
rebuild. With an Apple developer certificate, put it in `Config/Local.xcconfig` to avoid that; see
`Config/Signing.xcconfig`.

## Calibration, screens and desk modes

- **Calibrate** records three poses: sitting (or standing) tall, looking straight ahead, and your
  usual slouch. The first is the baseline. The second is the zero for neck bend in degrees
  (AirPods only). The third sets the limits (`PersonalLimits`), within 0.5 to 1.6 times the
  standard ones.
- **Screens:** with several monitors the face is turned differently for each. Each direction gets
  its own camera reference (`Baseline.cameraPoses`, matched by face yaw). A new direction is
  learned after 20 seconds while the AirPods say the head is level (`PoseLearner`).
- **Earbuds:** only one AirPod sends motion and each sits at its own angle, so each has its own
  zero (`EarbudTracker`).
- **Sitting / Standing:** separate baseline and limits per mode. Standing stops the sitting clock.
- **Neck strain:** time with the head bent more than 20 degrees from straight ahead is counted
  per day. This is head angle against gravity, not a clinical neck measurement.
- `defaults write dev.andrea.Posture diagnostics -bool YES` writes the live numbers to
  `~/Library/Caches/dev.andrea.Posture/diagnostics.json` every 2 seconds.

`scripts/package.sh` makes `dist/Posture-<version>.zip` to send to someone else: the app for Apple
silicon and Intel, plus install notes (`scripts/read-me-first.txt`). The app is not notarised, so the other Mac needs "Open Anyway" once, as the notes say.

## Layout

| Path | What |
|------|------|
| `Sources/PostureCore` | The logic, with no sensors or UI: readings vs. baseline, when to nudge, self-calibration (`BaselineTuner`), worn detection, sitting time, insights, daily stats |
| `Tests/PostureCoreTests` | Unit tests for that logic |
| `App/CameraSensor.swift` | Camera capture and Vision face and shoulder detection |
| `App/HeadphoneSensor.swift` | AirPods head tilt through `CMHeadphoneMotionManager` |
| `App/AppModel.swift` | Wires sensors to the logic, calibration, settings |
| `App/PanelView.swift` | The menu bar panel: hero, live signals, today, actions |
| `App/HeroCard.swift` | The coloured card with the figure, score and advice |
| `App/PostureFigure.swift` | The drawn figure, shared by the panel and the menu bar icon |
| `App/TodayCard.swift` | Day timeline and seven-day bars |
| `App/SettingsView.swift` | The settings page |
| `App/NudgeOverlay.swift` | The glow on the screen edges |
| `App/Companion.swift` | Eye care, blur, stretches, deep work, locking and tension |
| `App/MacControl.swift` | Locking, music and Do Not Disturb |

## Tuning

Limits live in `Thresholds` (`Sources/PostureCore/Models.swift`); the Sensitivity setting scales
all of them. Timing (nudge delay, repeat interval) lives in `PostureMonitor.Config`.

If "Head tilt" in the panel shows "up" when you look down, flip it and restart the app:

```sh
defaults write dev.andrea.Posture invertHeadPitch -bool YES
```

A Debug build can render the panel to an image without sensors:

```sh
build/Build/Products/Debug/Posture.app/Contents/MacOS/Posture --snapshot slouch /tmp/panel.png
```

The states are `good`, `slipping`, `slouch`, `notice`, `setup`, `away`, `paused`, `calibrating`,
`settings`, `icons` and `glow`. Prefix one with `light-` for the light appearance.

## Tilting the screen

Tilting the lid moves the camera, so the same posture lands elsewhere in the picture. The app reads
the MacBook's lid angle sensor (`App/LidSensor.swift`) and moves the saved baseline by the matching
geometry (`Sources/PostureCore/Lid.swift`), so no recalibration is needed. The camera is not judged
while the lid moves. The camera's field of view starts as a guess (40°) and is learned from the first
tilts of 6° or more. The sensor does not see the whole laptop being moved or raised: recalibrate then.
Center Stage is kept off for this app, because it reframes the picture to follow the face.

## Hand on the chin

A hand on the chin or face changes the face box and tilts the head. The camera looks for hands
(Vision hand pose) and, after two frames in a row with one on the face, the panel shows "Thinking":
nothing is judged, learned or counted until 3 seconds after the hand is gone
(`Sources/PostureCore/HandAtFace.swift`). It needs some picture below the chin: if the face sits at
the very bottom of the frame, tilt the screen towards you.

## Companion features

`App/Companion.swift` runs everything that is not judging posture; each part has a switch under
Settings > Features. The logic lives in `Sources/PostureCore`, one file per feature.

- **Eye care** (`EyeCare.swift`): eye openness from Vision's face outline, 15 times a second. A blink is
  a short dip below the recent median. Staring is judged against the person's own usual rate, after 15
  minutes of learning. A 20-second rest is asked for every 20 minutes of screen time.
- **Blur** (`ScreenBlurRamp.swift`): creeps in from 4 seconds into a slouch, clears on sitting up.
- **Prediction** (`SlouchPredictor.swift`): the usual minutes until a slouch (after 5 similar sits), and
  posture that is sinking towards the limit.
- **Stretches** (`StretchCoach.swift`): followed with the AirPods, or the camera without them.
- **Deep work** (`FocusGuard.swift`): nudges wait after 10 steady minutes, for at most 25, and during
  calls (microphone in use). Do Not Disturb needs two shortcuts, added from Settings.
- **Lock when leaving** (`FocusGuard.swift`): 20 seconds with nobody seen and nothing touched, then a
  10-second warning. Not while something keeps the display on. Locking uses a private macOS call.
- **Tension** (`Tension.swift`): hands at the mouth, jaw or face and raised shoulders, per app.

With diagnostics on, `eyes.json` next to `diagnostics.json` holds the recent eye numbers. Replay it with
`EYE_TRACE=<path> swift test --filter testRecordedTrace`.

## Good to know

- Locking (`SACLockScreenImmediate`) and the lid angle sensor are not public Apple interfaces, so a macOS
  update can break them. The rest keeps working without them.
- It has been used on one MacBook Air so far. Reports from other Macs are welcome.

## License

[MIT](LICENSE)
