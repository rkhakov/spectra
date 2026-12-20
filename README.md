<div align="center">

<img src="docs/images/icon.png" width="112" alt="Spectra icon">

# Spectra

A line-up game with glass balls for Mac, iPhone and iPad: move one ball a turn and line up five of a color.

[![CI](https://github.com/rkhakov/spectra/actions/workflows/ci.yml/badge.svg)](https://github.com/rkhakov/spectra/actions/workflows/ci.yml)

</div>

https://github.com/user-attachments/assets/7b3b028f-c5ea-4489-9ca0-26f6d260bbcc

## What it is

Spectra is a quiet puzzle you can play a few moves at a time. The board is 9×9 with balls in seven colors. You move one ball per turn; when five or more of one color stand in a straight line, they burst and score. When a move makes no line, three more balls drop in. The game ends when the board is full.

<p align="center">
  <img src="docs/images/screenshot.png" width="380" alt="The board with a ball selected and its path through empty cells lit">
  <img src="docs/images/settings.png" width="380" alt="The settings panel over the board: sound effects, music, path preview, best score">
</p>

## Download

For the Mac (macOS 15 or later, Apple silicon or Intel): **[Spectra.dmg](https://github.com/rkhakov/spectra/releases/latest/download/Spectra.dmg)** from the [latest release](https://github.com/rkhakov/spectra/releases/latest). Open it and drag Spectra to Applications.

The app is not signed with an Apple Developer ID, so macOS blocks the first launch. Open it once, close the warning, then go to System Settings → Privacy & Security and click Open Anyway next to the Spectra message. After that it opens normally. Or, in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Spectra.app
```

There is no download for iPhone and iPad: iOS installs only signed apps. Build it from source in Xcode, see [Build and run](#build-and-run).

## Rules

**A ball moves through empty cells only.** Pick a ball, then an empty cell. The ball takes the shortest path, horizontally and vertically, never diagonally and never through another ball. If there is no path, the move is refused.

**Five or more in a straight line clear.** Rows, columns and both diagonals count. All lines a move makes clear at once; a ball shared by two lines is removed once, and each line scores in full.

**Longer lines pay more.** A line of n balls scores n × (n − 4):

| Line | 5 | 6 | 7 | 8 | 9 |
|---|---|---|---|---|---|
| Points | 5 | 12 | 21 | 32 | 45 |

**A miss brings three more.** The next three balls are shown under NEXT. After a move that clears nothing, they drop onto random empty cells (and clear if they happen to make a line). After a move that clears, they wait.

**The game ends on a full board.** There is no score cap. A game starts with five balls.

The rules in Russian, as first written: [docs/rules.ru.md](docs/rules.ru.md).

## Features

**Glass balls drawn live in Metal.** Swirls inside every ball, shadows and light on the board, sparks when a line bursts, spring animations on every move. The app icon is rendered with the same ball shader.

**Path preview on the Mac.** With a ball selected, the route to the cell under the pointer lights up before you click. It can be turned off in Settings. On iPhone and iPad there is no pointer, so there is no preview.

**One step of undo.** Take back the last move, including the balls it dropped.

**Sound made in code.** Sound effects and ambient music are synthesized while you play; the app ships no audio files. Effects and music each have an on/off switch and a volume slider. On iPhone, moves and clears also come with haptics.

**Best score** is kept between launches and can be reset in Settings.

## Keys (macOS)

| Action | Key |
|---|---|
| New game | ⌘N |
| Undo move | ⌘Z |
| Settings | ⌘, |
| Close settings | Esc |
| Play again (on the game-over card) | Return |

## Build and run

Needs Xcode 26 or later (the app uses the macOS 26 / iOS 26 SDK for Liquid Glass) and runs on macOS 15 or later and iOS 18 or later.

Rules tests (the `SpectraCore` package):

```bash
swift test
```

Build the Mac app into `build/` and open it:

```bash
scripts/run-mac.sh
```

Build the same `build/Spectra.dmg` that a release ships, optionally with a version number:

```bash
scripts/make-dmg.sh 1.0.0
```

Pushing a tag such as `v1.0.0` runs the Release workflow, which builds that DMG and publishes it as a GitHub release.

For iPhone and iPad, open `Spectra.xcodeproj` in Xcode and run the `Spectra` scheme on a device or simulator. To run on your own device, pick your team under Signing & Capabilities and change the bundle identifier (`dev.spectra.game`) to one of yours.

Re-render the app icon after changing the ball shader:

```bash
scripts/make-icon.sh
```

## Project layout

| Path | What is there |
|---|---|
| `Sources/SpectraCore/Game.swift` | The rules: board, paths, lines, scoring, spawning |
| `Tests/SpectraCoreTests/` | Tests for the rules |
| `App/BoardScene.swift` | Where every ball is drawn and how it animates |
| `App/Shaders.swift`, `App/Renderer.swift` | Metal shaders and the renderer |
| `App/ContentView.swift`, `App/SettingsPanel.swift` | SwiftUI screens |
| `App/Audio.swift` | Synthesized sound effects and music |
| `scripts/` | Icon renderer, Mac build and DMG scripts |
| `promo/` | The code that makes the promo video |

## About the video

The trailer is generated by code in `promo/`. The board scenes are rendered offline, frame by frame, by the game's own `BoardScene` and Metal shaders playing a scripted game; the interface scenes come from a recording of the app window running that same game. The music is synthesized in `promo/music.swift`, no samples. Build commands are at the top of each file. The window recording (`promo/build/ui-take.mov`) is a working file and is not in the repository, so a full re-render needs a new capture of the same scripted game.

## License

[MIT](LICENSE)
