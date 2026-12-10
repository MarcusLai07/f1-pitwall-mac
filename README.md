<div align="center">

<img src="PitWall/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="96" alt="">

# Pit Wall for Mac

**F1 live timing, track map and telemetry as a native macOS app.**<br>
A Swift port of the [Pit Wall browser extension](https://github.com/MarcusLai07/f1-pitwall), built to use a fraction of the memory and CPU.

</div>

> **Early port.** The core board works: sign in to F1 TV, follow a live session or replay one from F1's archive, with the timing tower, the 3D track map, telemetry and race control. The extension's championship, calendar, race brief, team radio, lap times and race trace aren't ported yet.

## Why a native app

Measured on the extension in a Chromium browser while replaying a session, Pit Wall cost about **510 MB** of memory (its own page, the browser's graphics process and its main process) and kept about **0.9 of a CPU core** busy, mostly from the 3D map redrawing on every display frame.

This app does the same work natively:

- **SwiftUI** for the board, with native split views you can drag.
- **Metal** for the track map. It redraws at most 30 times a second, and only while something moves. A paused replay draws nothing.
- **Packed numeric buffers** for car positions and telemetry, parsed off the main thread. The downloaded text isn't kept.
- **The Keychain** for the F1 TV token. Your password goes only to F1 and is never stored.

## Requirements

- macOS 15 or later
- An F1 account with F1 TV for replays, telemetry and team radio. Without one, live mode shows F1's free feed: timing, positions and race control.

## Build

```bash
brew install xcodegen
```

```bash
xcodegen generate && open PitWall.xcodeproj
```

Then run the **PitWall** scheme. The project is generated from [`project.yml`](project.yml), so add files on disk and run `xcodegen generate` again rather than editing the Xcode project. To build your own copy, change `DEVELOPMENT_TEAM` in `project.yml` to your team, or sign it to run locally.

## How it's laid out

| Folder | What's in it |
|---|---|
| `PitWall/Core` | The store, F1's JSON topics and how their patches merge, the car sample buffers |
| `PitWall/Data` | F1 TV sign-in, the season catalog, the live feed (SignalR over server-sent events) and archive replay |
| `PitWall/Map` | The Metal track map: circuits, the coordinate fit, cars, labels and camera |
| `PitWall/UI` | The window: header, timing tower, telemetry, race control, replay bar and session picker |
| `PitWall/Resources/Circuits` | Track outlines and 3D geometry, shared with the extension |

## Not affiliated

Pit Wall is an unofficial project and isn't associated with Formula 1 or its companies. F1, FORMULA ONE and related marks are trademarks of Formula One Licensing B.V.

## License

[MIT](LICENSE)
