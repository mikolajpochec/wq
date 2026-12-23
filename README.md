<p align="center"><img src="docs/assets/icon.png" width="128" alt=""></p>

<h1 align="center">WindowQueue</h1>

<p align="center"><b>Every window on your Mac in one queue you drive from the keyboard.</b></p>

<p align="center">
  <a href="https://github.com/mikolajpochec/wq/releases/latest"><b>Download</b></a> · macOS 14+ · Apple silicon and Intel · Free and open source
</p>

<p align="center">
  <a href="https://github.com/mikolajpochec/wq/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/mikolajpochec/wq?style=flat-square&color=f05138"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-24292f?style=flat-square&logo=apple">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-native-f05138?style=flat-square&logo=swift&logoColor=white">
  <a href="LICENSE"><img alt="License: GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-24292f?style=flat-square"></a>
</p>

---

### One queue for every window
All your windows in one ordered list, shown in a strip on the side of the screen. Step through
it, and carry a window earlier or later.

<img src="docs/assets/keys-queue.svg" alt="⌥[ / ⌥] previous / next window; ⌥⇧[ / ⌥⇧] move the window earlier / later">

<img src="docs/assets/queue.webp" width="600" alt="Stepping through windows and carrying one up the queue">

### Tiling that follows the queue
Tap <kbd>⌥</kbd> on its own to aim at windows, then pick a layout. Reorder the queue and the tiles
follow. Fixed-shape windows like the iOS Simulator keep their proportions.

<img src="docs/assets/keys-tiling.svg" alt="While aiming: ⇧] aim at windows; → go to the layouts; ↩ tile; ⌥⇧[ / ⌥⇧] move a window, the tiles follow">

<img src="docs/assets/tiling.webp" width="600" alt="Tiling the Simulator, Code and Terminal, then reordering them">

### Shortcuts that are yours
Change any shortcut, and add your own. Open Raycast, Spotlight or Alfred with a double tap of
<kbd>⌥</kbd>, or put any shell command on a key, such as opening a new terminal window.

<img src="docs/assets/keys-shortcuts.svg" alt="Double tap ⌥ to open Raycast, Spotlight or Alfred; ⌥↩ a command of your own, such as a new terminal">

<img src="docs/assets/shortcuts.webp" width="600" alt="Choosing what a double tap does and recording a shortcut in Settings, then opening Music from the launcher and a new terminal">

### Act on many windows at once
Tap <kbd>⌥</kbd> on its own to aim at windows without leaving the one you are in. Aim at one or at
several, then focus, group, tile, move or close them with one key.

<img src="docs/assets/keys-aiming.svg" alt="Tap ⌥ to start aiming; [ / ] move the aim; ⇧] aim at more windows; ↩ focus; Q close every aimed window">

<img src="docs/assets/aiming.webp" width="600" alt="Aiming at three windows and closing them together">

### Workspaces
Jump to a workspace by number, find an empty one, or take the window along. It goes
straight there and your pointer stays where it is.

<img src="docs/assets/keys-workspaces.svg" alt="⌥1…9 go to workspace; ⌥⇧1…9 take the window there; ⌥0 go to an empty workspace">

<img src="docs/assets/workspaces.webp" width="600" alt="Switching workspaces and taking a window along">

### Groups
Put the windows of one job together and they take a single place in the strip. Step into a group
to see what is in it, or lock it and cycling stays inside until you are done.

<img src="docs/assets/keys-groups.svg" alt="Tap ⌥ to start aiming; ⇧] aim at more windows; G group them; ⌃⌥L lock cycling to the group">

<img src="docs/assets/groups.webp" width="600" alt="Grouping Mail and Chat next to an existing group, then cycling locked to the new group">

<details>
<summary><h3>More features</h3></summary>

- **Window finder** (<kbd>⌥</kbd> <kbd>Space</kbd>) that takes you to a window when you type part of its name.
- **Declutter** (<kbd>⌥</kbd> <kbd>D</kbd>) that brings every window into view, none on top of another, resized as little as possible.
- **Bound keys** that jump straight to a window or an app.
- **Preferred sizes** (test feature) that keep a window's width, height or ratio when tiled.
- **Fullscreen and maximize** that keep clear of the strip.
- **Multiple monitors**, each with its own strip.
- **Focus follows the mouse**, if you like it that way.
- **Pictures and recordings** of a single window.
- **A welcome tour** that lets you try it all on a pretend desktop.

</details>

---

## Install

1. Download the DMG from the [latest release](https://github.com/mikolajpochec/wq/releases/latest)
   and drag **WindowQueue** into **Applications**.
2. Open it. macOS blocks the first launch because the app isn't notarized: choose **Done**, then
   **System Settings › Privacy & Security › Open Anyway**.
3. Follow the tour, and allow **Accessibility** access when it asks.

Or build it yourself: `make install` (needs Xcode command line tools).

## More

- [Guide](docs/GUIDE.md): every feature and setting in detail
- [Specification](docs/SPECIFICATION.md): exact behaviour, for contributors
- [Changelog](CHANGELOG.md)

## License

[GNU GPL v3.0](LICENSE)
