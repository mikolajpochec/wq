# Changelog

## 1.7.3 (2026-12-24)

- **Preferred window sizes are no longer marked as a test feature.** They work as before; only the label is gone, from What's New and the guide.

## 1.7.2 (2026-12-24)

**Welcome tour**

- **It shows clearly what to do.** Each page and tip has a "Your turn" card right under the pretend desktop, with the keys to press, the next step marked and each one ticked once done.
- **It says how to go on.** As soon as everything on the card is done, "Press ↩" shows under it, with where it leads. When the search or aiming mode is still open and needs ↩ itself, it tells you to press Esc first.
- **It survives a restart.** If WindowQueue quits while the tour is open, the tour goes on from the same page the next time it starts.

**Also**

- **WindowQueue comes back after you grant Screen Recording.** When macOS quits it to apply the permission, it now opens again by itself.
- **What's New shows only what is new.** A feature is in the What's New window for as long as you are on the minor version that brought it, so 1.7 no longer presents what came in 1.6. With nothing new, the menu bar item is gone too.

## 1.7.1 (2026-12-23)

**Selection and focus**

- **Grouping or moving aimed windows leaves you where you are.** Grouping windows from aiming mode, or sending the window you aim at to the start or end of the queue, no longer marks another window than the one you type in, so super+Q closes the right one. To lock cycling to a group you are not in, step into it first or aim at it.
- **Stepping on from a group you left.** After "Back to the strip", the next step goes to the window before or after the group instead of jumping to an end of the queue.
- **Launched apps open where you are.** When an app you launch opens its window on another workspace, the window now comes to the workspace you are on instead of taking you away. That includes apps that ask something first, like Chrome with its choice of a profile.

**Strip**

- **The strip changes with the key press.** When you switch workspace, its number, windows and marked window are there at once instead of after the slide.
- **One switch at a time.** While macOS slides to another workspace, the shortcuts for switching do nothing, instead of lining up another slide behind it.
- **Aim before you land.** Aiming mode opens during the slide, on the windows of the workspace you are going to.

**Welcome tour**

- **Nothing moves on by itself.** A tip you have tried stays up until you press ↩ or click Next Tip. ↩ also turns the pages, once you have tried what a page asks for.
- **Every page fits the window.** The Aiming page no longer hides part of its list below a scroll, and Setup shows all its settings at once.

## 1.7.0 (2026-12-23)

**New**

- **Commands of your own.** Give any shell command a shortcut, such as ⌥↩ for a new terminal window (`open -na Ghostty`). Add them in Settings › Shortcuts › Commands, or edit `~/.config/windowqueue/commands.json` by hand; a change to the file applies as soon as it is saved. Write `super` for the super key, and the shortcut follows it if you change it. They work in aiming mode too.
- **Preferred window sizes (test feature).** Resize a window to your liking, then keep its current width, height or ratio. Press ⌃⌥S, or right-click its icon on the strip and choose **Preferred Size**. Tiling and declutter then aim for it and share the rest of the screen among the other windows. Set it for all of an app's windows and it is remembered after a restart.
- **Monitor shortcuts work in aiming mode.** With windows aimed, super+⌃⇧Space sends them all to the next monitor, and super+⌃⇧[ / ] to the one on the left or right. Without ⇧, the focus moves there.
- **Unbind a key.** Press super+J (or super+B), then ⌫, then a bound key to free it. Settings › Shortcuts › Bound keys lists every bound window and app, each with a button to remove it.

**Moving windows**

- **Moving a window to another workspace is instant and leaves the pointer alone.** The window goes straight there, on its own, even when its app has other windows elsewhere. Where macOS refuses the direct way, the Dock carries it along, also without the pointer. Holding the window by its title bar is only the last resort.
- **More moves work.** A window can be sent to a workspace on another monitor, a tiled layout can move to another workspace as one, and moving a window past a group takes one press.

**Selection and focus**

- **The marked window is the one you type in.** After scrolling on the strip, closing a window you only aimed at, locking a group from aiming mode and in several other cases, another window could stay marked, and super+Q closed that one.
- **Aiming never takes in a window you did not pick.** When windows closed, opened or changed workspace while you aimed at several, another one could join them, and super+Q would close that one too.
- **The strip follows clicks in every app.** Some apps, Firefox-based browsers above all, can go on reporting a window closed long ago as the focused one, so a click didn't select the window you clicked.
- **A new window gets the focus every time**, whether it was opened with a command, a quick mark or the launcher, and it lands on the monitor you're working on straight away.
- **The next window comes up after a close**, and its tiled layout with it. Closing a window you aren't using leaves you where you are.
- **Shortcuts pressed while a workspace is still sliding in act on the window you arrive at.** Close, fullscreen and the like used to hit the window you had just left.
- **Coming back to a workspace selects the window you last used there**, also after a visit to an empty one.
- **You are no longer pulled back** after closing a workspace's last window, or when you switch workspace right after changing, closing, moving or scrolling to a window.
- **Clicks, ⌘Tab and shortcuts win.** WindowQueue no longer takes the keyboard back from a window you have just gone to, and with focus follows mouse the pointer no longer undoes a keyboard switch.

**Queue, groups and bound keys**

- **Popups stay out of the queue.** Find bars, tab previews and similar windows no longer get an entry of their own.
- **Windows keep their place.** Hidden apps, native tabs and windows back from macOS fullscreen return to where they were, with their group, name, colour and size.
- **Bound keys stay with their window** through title changes, native tabs, hiding and restarts.
- **Clicks and drags on the strip are steady.** Clicks reach the right window with the strip enlarged or longer than the screen, a tiny drag no longer throws an icon several places, and sliding off a tile cancels the click.
- **The window finder keeps up with your windows** while it is open, finds "Źródło" when you type "zrodlo", and lets go of the keyboard when you click elsewhere.

**Tiling and fullscreen**

- **Layouts hold together** through macOS fullscreen, minimizing, and plugging or unplugging a monitor, and they are made on the monitor the windows are on.
- **⌥F is dependable.** It works on the window you aim at, can be undone for windows that can't fill the screen, and picking a window behind a fullscreen one ends fullscreen so that you can reach it.
- **Declutter gives tidier results.** It respects the sizes windows accept, and lays out many large windows as a grid instead of narrow slivers.

**Speed and settings**

- **No more freeze at launch, and a stuck app no longer holds up the strip.** WindowQueue also does less in the background and uses less memory.
- **Recording a shortcut doesn't run it**, Settings says which two actions share one, and changing the super key keeps your own shortcuts.
- **One setting WindowQueue can't read no longer resets the others beside it.**
- **Safer updates.** An update waits for WindowQueue to quit, checks that the new version runs on your macOS and keeps the old copy if the new one can't be put in place.
- **VoiceOver reads and presses the strip's icons, tiles and menus**, and Reduce Motion is respected.
- Many smaller fixes to groups, outlines, name popups, screenshots, recordings and the tour.

## 1.6.3 (2026-12-10)

- **Faster workspace switching.** super+1…9 now uses macOS's own “Switch to Desktop N” shortcut, the one ⌃1…⌃9 triggers, so the slide starts as soon as you press the keys: about 0.2 s sooner than before. It works even if that shortcut is off in System Settings. Workspaces past 9 still get there the old way.

## 1.6.2 (2026-11-30)

- **Shortcuts keep working next to password fields.** Aiming, the quick-mark prompt and search now work while another app has secure input on: a password or 2-step verification field in a browser, or a terminal's secure keyboard entry (Ghostty, for example, turns it on by itself at password prompts). Before, they opened but heard no keys, so WindowQueue's shortcuts seemed to stop working at random.

## 1.6.1 (2026-11-26)

- **Step between monitors.** ⌃⌥[ and ⌃⌥] go to the monitor on the left or the right, coming round at the ends. Add Shift (⌃⌥⇧[ and ⌃⌥⇧]) to take the window along. All four can be changed in Settings › Shortcuts.
- **What's New.** After an update, a window shows the new features you haven't seen yet, each previewed on a pretend desktop and then yours to try; with several, one page each. Reopen it any time from the menu bar icon (**What's New…**).
- **Fewer freezes.** Listing the running apps no longer runs on the main thread on every refresh, so a busy LaunchServices no longer stalls WindowQueue (a refresh now costs about 1–2 ms instead of 15–30 ms). Typing in other apps can't freeze while aiming or a quick-mark prompt is up, and an unresponsive app holds WindowQueue up for at most a second instead of about six.
- **Super key taps.** Tapping the super key to open aiming mode and again to leave it no longer sets off the double tap (for example opening Spotlight) when WindowQueue was briefly busy. Switching monitors with ⌃⌥Space no longer opens aiming mode when Option is let go.
- **Windows on other monitors.** A window moved to another monitor and maximized stays there when the fullscreen shortcut restores it. Chrome windows sent to another monitor fill it properly, and a secondary display's menu bar is kept out of the tiling area. Maximized windows sent across fill the new monitor even with an outer gap over 12 pt, and leaving fullscreen after the remembered monitor was unplugged keeps the window on screen.
- **Naming windows.** The name field takes the keyboard straight away, also while aiming, and the name and colour menu opens beside the strip on whichever side it sits.
- **Launcher.** Spotlight opens even when Raycast or Alfred has taken over ⌘Space. Settings › Aiming › Launcher shows a custom command with Edit and Clear buttons.
- **Tour.** On the Tips page, Q while aiming at several windows closes all of them, as in the app.
- **Diagnostics.** Main-thread stalls of 0.5 s or more are noted in events.log; with diagnostics on, a longer one also saves a sample of the app to ~/Library/Logs/WindowQueue.

## 1.6.0 (2026-11-23)

- **Resize tiled windows without breaking the layout.** Drag the edge or corner of a tiled window and the windows next to it follow the edge as you drag, for as long as you hold the button; dividers that line up (the rows of a grid, the windows of a stack) move together. A window that can't get any smaller stops the drag instead of being pushed off screen, and terminals that size themselves to whole rows and columns of text keep up too. Moving a window by its title bar still frees the layout.

## 1.5.1 (2026-11-23)

- **Updates install themselves.** When a new version is out, **Install and Relaunch** downloads it from GitHub, checks it is signed by WindowQueue's developer, replaces the app and reopens it; no more browser and DMG. If it can't (for example when WindowQueue isn't in a writable folder), the window says why and offers the release page.
- **Settings reorganised.** Eight tabs, one per area: **General**, **Queue**, **Strip**, **Aiming**, **Focus**, **Tiling**, **Shortcuts** and **Animations**. Rarely changed settings sit in an **Advanced** section at the end of each tab, and many settings were renamed to say what they do. **Queue** has one choice for what each strip lists (all windows, the windows on its monitor, or the windows on the workspace in view) in place of three separate settings; your current choice is kept.
- **Rectangle integration removed.** WindowQueue tiles windows itself, so it no longer writes Rectangle's screen-edge gaps or restarts it. Gaps it set earlier stay in Rectangle's settings until you change them there.

## 1.5.0 (2026-11-23)

- **Tour tips move on when you're done.** A tip on the Tips page plays its preview once, with no countdown bar, then waits until you've used all its shortcuts. The next tip you haven't done then comes up. A shortcut pressed right after finishing a tip counts for the next one.
- **Groups is a tip.** It is the last tip on the Tips page instead of a page of its own.
- **Maximize and Fullscreen are separate tips.** The Fullscreen one starts with windows already tiled and asks you to go fullscreen and come back to the layout.

## 1.4.3 (2026-11-23)

- The Tips page of the tour no longer moves on to the next tip by itself, neither when a tip's preview ends nor when you've tried its shortcuts. The tip stays on screen (ticked once done) until you pick another; "Watch Preview" plays it again.
- Pressing the group shortcut (G) in aiming mode with a single grouped window aimed, or a group's tile aimed at whole, now ungroups it; the aiming panel offers "Ungroup" there.

## 1.4.2 (2026-11-17)

- Fixed: two quick taps of the super key did nothing on a workspace with no windows. The double tap's action (e.g. opening the launcher) now runs there too.

## 1.4.1 (2026-11-16)

- Colouring the window you're aiming at now shows: its icon keeps its colour's glow inside the orange aim box (before, the box hid it, so the colour seemed not to take), and every colour change is confirmed in a popup, e.g. "Colour: Teal".
- Picking a colour or saving a name while aiming ends aiming, with the selection where it was, instead of bringing back the layout menu or the window popup. Dismissing the menu with Esc still returns to aiming.

## 1.4.0 (2026-11-16)

- **Name and colour windows:** right-click a window on the strip, or press ⌥T, to give it a name or a colour. A coloured window gets a border in its colour on screen and a soft glow of that colour behind its icon on the strip; the selected window shows its colour in the selection box instead, so the two never look alike. A named window gets a tag with its name on the window, and the name replaces its title on the strip, in the popup and in search. Names and colours last until WindowQueue quits, like groups.
- **Colour a whole group:** a grouped window's menu also has **Group Colour**, which colours every window in the group (a window's own colour wins).
- **Colours from the keyboard:** in the menu, 1–9 picks a colour, 0 clears it and N names the window; `[` and `]` (or whatever the cycle shortcuts are bound to) move up and down and Space picks. ⌥⇧T steps the window through the colours without a menu. While aiming, both apply to every aimed window and the aim stays as it was; the aiming tiles have a **Colour** button too.
- **Quick marks:** ⌥B and then a key binds the selected window to that key, ⌥⇧B binds its whole app; ⌥J and then the key jumps back to it. An app mark walks through the app's windows when pressed again from inside it, and starts the app when none is open. Marks persist across restarts, and the "press a key" prompt stays on screen until a key is pressed or Esc cancels. Rebindable in Settings › **Hotkeys**; the tour's last page has a tip to try it on.
- The tour's Setup page has a **Hide the Dock** button: it turns on the Dock's auto-hide so the strip gets the edge and windows get the room (**Show It Again** undoes it).
- The picture in the popup over a tiled window shows its whole layout: every window of the tile group in its place, the hovered one outlined and the rest dimmed.
- Fixed: cycling to another window while a workspace switch was still sliding took you back to the workspace you were leaving. The step now waits for the switch to land and starts from the window in front there.

## 1.3.1 (2026-11-12)

- **⌘Tab cycles the queue:** ⌘Tab selects the next window and ⌘⇧Tab the previous one, in place of the macOS app switcher, which comes back when WindowQueue quits. Settings › General › Queue › **Cycle with Tab** switches it to ⌥Tab or off. A shortcut you set to the same keys keeps them.
- **Peek in invisible mode:** with the strip hidden, resting the pointer at the strip's edge for a moment brings it back until the pointer leaves, so it can be used with the mouse. Passing by does not show it. Settings › Strip › Visibility › **Peek when the pointer rests at the edge** and **Peek after** (0.1–1 s, 0.4 s by default).
- **Group exit doors:** a group's strip shows a door before its first window and after its last one; cycling past them leaves the group. The door the next step goes through lights up, and clicking a door leaves the group. Choose Always, At the ends or Off in Settings › Strip › Appearance › **Group exit doors**.
- **Reorder a group by dragging:** drag a window along a group's strip to reorder the group. In a tiled group this rearranges the layout too, with the cell it will take outlined while dragging, so a tiled group's windows can now be moved with the mouse.
- **Placeholders for windows too big to tile:** a window that cannot be made small enough for its place waits behind a placeholder showing its app, title and why it is not shown, instead of overlapping its neighbours. Click the placeholder, or focus the window, to bring it out. Settings › Tiling › **Placeholders for windows too big to tile**.
- With the per-monitor queue scope, each monitor's queue can also keep to the workspace that monitor has on show. Settings › General › Queue › **Also keep to the workspace on show**.
- Tiling learns the size limits of windows that settle at another size late or keep refusing, and lays the group out again so the others make room.
- Sending a window in a group fullscreen takes over only that group: cycling skips the group's other windows but still steps out to the rest of the workspace, and the group keeps its place on the strip. In a tiled layout, fullscreen cascades only that layout's windows into the strip's stack tile, which keeps the layout's tile mark.
- Fixed: the iOS Simulator (Device Hub in Xcode 27) never showed up in the queue. Its windows are now listed, focused and followed like any other app's.
- Fixed: with the group strip replacing the main strip, aiming at several of the group's windows drew the orange highlight one place too early.

## 1.3.0 (2026-10-05)

- On macOS 26 and later the strip, group strip, action panel, title popup, search and tiling menu sit on the system's Liquid Glass. The strip and group strip use the Dock's thicker glass, lit along the top and bending what's behind them at the edge; menus and popups use the standard glass. Earlier macOS keeps the translucent look it had.
- The highlights inside the panels follow the rounder corners of the panel they sit in.

## 1.2.0 (2026-10-03)

- New setting, Settings › General › Queue › **Wrap around at the ends of the queue** (on by default). Turned off, cycling with ⌥[ / ⌥] and moving the aim stop at the first and last window instead of coming round to the other end.

## 1.1.3 (2026-10-03)

- Maximizing a tiled window with ⌥M frees its layout, as moving or resizing it by hand does. Fullscreen (⌥F) still keeps the layout.

## 1.1.2 — 2026-10-03

- Focusing a tiled window brings up the whole layout even when another window of one of its apps — a second Chrome window, another terminal — was on top of it.

## 1.1.1 — 2026-10-03

- Update checks read the latest release from its page on GitHub instead of GitHub's API, which allows only 60 requests an hour per network and then refuses ("GitHub answered 403").
- A failed automatic check tries again an hour later instead of the next day.

## 1.1.0 — 2026-10-03

- **Update checks:** WindowQueue looks for a new release on GitHub at launch and once a day. A new version is announced once, with its notes and a Download button that opens the release page; after **Not Now**, an **Update Available** item stays in the menu bar menu. Nothing is ever installed for you.
- **Check for Updates…** in the menu bar menu, and Settings › General › Updates to turn automatic checks off or check now.

## 1.0.1 — 2026-10-03

Welcome tour improvements.

- Moving the aim is shown as `[` / `]`, the keys used everywhere else; the arrows still work.
- A new **Close windows** tip: ⌥Q, or Q while aiming.
- ⌥0 on the pretend desktop adds a workspace when every one is in use, so the Workspaces tip can always be finished.
- Opening the window finder (⌥Space) is enough for the Search tip.
- Finished tips get a check, the tour skips past them, and it ends on a new **All set** page once every tip is done.

## 1.0.0 — 2026-10-03

The first public release.

- **The queue:** every window in one ordered list, cycled with the super key and `[` / `]`, and
  reordered by shortcut or by dragging icons in the strip. The order is stable and remembered
  between runs, scoped to every window, a workspace or a monitor.
- **The strip:** a floating bar of app icons in queue order on any screen edge, with the workspace
  number, groups, and an invisible mode that shows it only while aiming.
- **Aiming mode:** tap the super key on its own to dim the screens and aim at windows without
  focusing them. Aim at several, then focus, tile, group, maximize, minimize, close, photograph or
  move them to a workspace in one go.
- **Tiling:** layouts from the aiming menu that respect fixed-proportion windows such as the iOS
  Simulator, and lay themselves out again when the queue is reordered.
- **Groups:** bundle windows into one strip entry, and lock a group so cycling stays inside it.
- **Workspaces and monitors:** switch and move windows by number, jump to an empty workspace, and
  move between monitors.
- Also: a window finder, declutter, maximize and fullscreen, screen recording and window photos,
  focus follows the mouse, a launcher shortcut (Raycast, Alfred or Spotlight) and Mission Control.
- **Welcome tour:** a pretend desktop to try everything in, then the few settings that matter most.
  Reopen it from the menu bar or Settings.
- Defaults adapt to the Mac: the super key avoids keyboard layouts where Option types letters, and
  the launcher falls back from Raycast to Alfred to Spotlight.
- Universal app (Apple silicon and Intel), macOS 14 or later, under the GNU GPL v3.
