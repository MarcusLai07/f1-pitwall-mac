<div align="center">

<img src="PitWall/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="96" alt="">

# Pit Wall for Mac

**F1 live timing, track map and telemetry as a native macOS app.**<br>
A Swift port of the [Pit Wall browser extension](https://github.com/MarcusLai07/f1-pitwall), built to use a fraction of the memory and CPU.

</div>

> **Early port.** Follow a live session, or replay any session since 2023 with no account (from [OpenF1](https://openf1.org)) or from F1's own archive with your F1 TV sign-in. The board has everything the extension's has (see below). Not ported: the extension's UI size setting and its compact side-panel view.

## Install

Download **PitWall-x.y.z.zip** from the [latest release](https://github.com/MarcusLai07/f1-pitwall-mac/releases/latest), unzip it and drag **Pit Wall** into Applications. It isn't notarized by Apple, so the first time you open it macOS stops it: open **System Settings → Privacy & Security** and click **Open Anyway**.

After that Pit Wall keeps itself up to date. When a new release is out, an **Update** button appears in its header (or use **Pit Wall → Check for Updates…**). It downloads the release from GitHub, checks it's intact and signed by the same developer, swaps it in and reopens.

## Why a native app

Measured on the extension in a Chromium browser while replaying a session, Pit Wall cost about **510 MB** of memory (its own page, the browser's graphics process and its main process) and kept about **0.9 of a CPU core** busy, mostly from the 3D map redrawing on every display frame.

This app does the same work natively. Measured the same way (Release build, Apple M5):

| | Memory | CPU |
|---|---|---|
| Open, nothing loaded | 45 MB | 0% |
| Live board: timing, map and race control | 81 MB | under 1% |
| Replaying a race from OpenF1 at 1×, the whole board | about 220 MB | about 11% of one core |
| The extension, replaying a race | about 510 MB | about 90% of one core |

The replay figure is CPU time over 90 seconds, with the window open but not in front.

How:

- **SwiftUI** for the board, in panels you resize by dragging the gaps between them. Each panel has a host of its own and redraws only when what it shows changes: the store works out each panel's view of the timing once per update.
- **Core Animation** for motion: rows sliding to new places, times rolling, flashes and pulses. The system's render server runs it, so it costs the app no CPU per frame.
- **AppKit drawing** for telemetry, which changes 8 times a second, so a tick never makes the window lay itself out again.
- **Metal** for the track map. It redraws at most 30 times a second, and only while something moves. A paused replay draws nothing.
- **Packed numeric buffers** for car positions and telemetry, parsed off the main thread. The downloaded text isn't kept.
- **The Keychain** for the F1 TV token. Your password goes only to F1 and is never stored.

## Replays without an account

Without an F1 TV sign-in, **Sessions → Replay** rebuilds the session from [OpenF1](https://openf1.org)'s free data: laps with sector and mini-sector results, positions, gaps, tyres, pit stops, race control, weather, car positions and telemetry. The timing loads in 5 to 30 seconds. Car positions and telemetry then load in 2.5-minute windows from wherever you are in the replay, up to 20 minutes ahead, because OpenF1 allows 30 requests a minute and sends its biggest tables slowly. The source chip says **loading cars** while the window you're watching is still on its way.

It's a little coarser than F1's archive: gaps update every few seconds, mini-sectors fill in evenly through each sector, and pit stops are timed from their lane time. Team radio comes from OpenF1 too. Signed in to F1 TV, replays come from F1's archive instead.

A session more than six hours over doesn't change, so its OpenF1 data is kept in the app's Caches folder (up to 600 MB). Opening it again takes about a second.

## What's on the board

- **Header:** time remaining, laps, track status, track time beside your time, and weather. With nothing on, it counts down to the next session. The **calendar** and **trophy** buttons open the season calendar and the championship (standings, who can still win, each driver's season, and the teams).
- **Timing tower:** positions, gaps, last and best laps, sectors with mini-sectors, tyres, pit stops and places gained. Click a driver to pick them. Click their tyre for every set they've run and each pit stop, with lane time and time stood still.
- **Drawer** under the tower: race control, investigations (each incident's latest status and penalty), track limits, every lap time, the race trace, and the **race brief** (forecast, what's at stake, Pirelli compounds, likely strategy, tyre sets left, rules and grid penalties). New race control messages pop up just above it.
- **Track map:** the 3D circuit with every car, names, follow, and banners for a new fastest lap or leader.
- **Telemetry** for up to five picked drivers (the leader when none are), the **sector leaderboard**, and **team radio** with optional on-device transcripts.
- **View** menu (⌥⌘1–4) shows or hides the drawer, telemetry, the sector leaderboard and team radio.

## Requirements

- macOS 15 or later
- Nothing else for replays: without an account they come from OpenF1.
- Optionally, an F1 account with F1 TV: live car positions, telemetry and team radio, and F1's fuller archive for replays. Without one, live mode shows F1's free feed: timing, sectors and race control, with each car placed on the map from its mini-sector times (usually within 50 m or so, and marked as estimated).

## Build

```bash
brew install xcodegen
```

```bash
xcodegen generate && open PitWall.xcodeproj
```

Then run the **PitWall** scheme. The project is generated from [`project.yml`](project.yml), so add files on disk and run `xcodegen generate` again rather than editing the Xcode project. To build your own copy, change `DEVELOPMENT_TEAM` in `project.yml` to your team, or sign it to run locally.

To publish a release, which copies of Pit Wall then offer as an update, run this from a clean `main` (it needs the [GitHub CLI](https://cli.github.com)):

```bash
Scripts/release.sh 0.2.0
```

It sets the version, builds, zips the app, tags `v0.2.0`, pushes and creates the GitHub release. The notes list the commits since the last release, or pass a Markdown file as the second argument.

## How it's laid out

| Folder | What's in it |
|---|---|
| `PitWall/Core` | The store, F1's JSON topics and how their patches merge, the car sample buffers |
| `PitWall/Data` | F1 TV sign-in, the season catalog, the live feed (SignalR over server-sent events), archive replay and OpenF1 replay |
| `PitWall/Map` | The Metal track map: circuits, the coordinate fit, cars, labels and camera |
| `PitWall/UI` | The window: header, timing tower, telemetry, race control, replay bar and session picker |
| `PitWall/Features/History` | Laps, pit stops and stewards' cases through a session, the drawer, and the tyre popover |
| `PitWall/Features/Brief` | The race brief |
| `PitWall/Features/Season` | Championship, calendar and the next-session countdown |
| `PitWall/Features/Radio` | Team radio playback and transcripts |
| `PitWall/Features/Board` | Map banners and the sector leaderboard |
| `PitWall/Features/Update` | Updating from GitHub releases |
| `PitWall/Resources/Circuits` | Track outlines and 3D geometry, shared with the extension |

## Not affiliated

Pit Wall is an unofficial project and isn't associated with Formula 1 or its companies. F1, FORMULA ONE and related marks are trademarks of Formula One Licensing B.V.

## License

[MIT](LICENSE)
