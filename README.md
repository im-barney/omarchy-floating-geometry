# omarchy-floating-geometry

Make apps reopen where you left them on [Omarchy](https://omarchy.org/)'s floating workspaces.

Omarchy 4.5 added floating workspaces, but every window opens at the same size in the middle of the screen. This small Hyprland module remembers each app's floating size and position, separately for each monitor. The next time you open that app on a floating workspace, it goes back to the same spot.

- **Per app.** Your terminal keeps one spot, your file manager another, and so on, keyed by window class.
- **Per monitor.** Each app has its own spot on each monitor. Monitors are identified by make, model and serial, not by port name, so a spot stays with its monitor across docks and cable swaps. On a monitor where an app has no spot yet, it uses the app's most recent spot, shrunk to fit.
- **Only deliberate changes count.** A window saves its geometry only after you move or resize it. Extra copies left where they opened don't overwrite your spot.
- **Second copies step aside.** If an app is already open on that monitor, the next copy opens 32px down and to the right.
- **Stays out of the way.** Tiled workspaces, dialogs, and apps that already have their own float rules are left alone. Windows are kept below the bar and inside the screen.

## Requirements

- Omarchy 4.5 or later, with the Lua Hyprland config (`~/.config/hypr/hyprland.lua`)
- Floating mode enabled on at least one workspace

Tested on Omarchy 4.5.0 with Hyprland 0.56.2.

## Install

```bash
git clone https://github.com/im-barney/omarchy-floating-geometry.git
cd omarchy-floating-geometry
./install.sh
```

The installer copies `floating-geometry.lua` to `~/.config/hypr/`. It also adds this line to `~/.config/hypr/hyprland.lua`, right after `require("default.hypr.toggles")`:

```lua
require("hypr.floating-geometry")
```

It backs up `hyprland.lua` before editing it, then reloads Hyprland and checks for config errors. Running it again updates the module.

### Manual install

Copy `floating-geometry.lua` into `~/.config/hypr/`. Then add `require("hypr.floating-geometry")` to `hyprland.lua` **after** `require("default.hypr.toggles")`. When two rules set a window's size and position, the one registered later wins, so it has to come after Omarchy's floating-mode rules.

## Usage

There is nothing to configure. Move and resize windows on a floating workspace, and they reopen the same way.

Spots are saved when a window closes, and checked every 5 seconds in case it never gets the chance, such as at logout or after a crash. They are stored in `~/.local/state/hypr/floating-windows.state`.

**To forget an app:** close it, delete its entry from that file, and run `hyprctl reload`.

**To forget everything:** delete the file and run `hyprctl reload`.

## Uninstall

```bash
./install.sh --uninstall
```

This removes the module and the `require` line. Your saved spots stay in `~/.local/state/hypr/floating-windows.state`, so delete that file if you don't want them.

## How it works

- Omarchy tags each window its floating mode opens with `omarchy-mode-opened`. For every app with a saved spot, the module registers one Hyprland window rule per connected monitor. Each rule matches that app's class, that tag, and that monitor (`workspace = "m[desc:<monitor description>]"`). It sets `size` and `move` using expressions clamped to the monitor's free area.
- About 300ms after a window opens, its geometry is noted as a baseline. A window is saved only when its geometry differs from that baseline. It is saved under the monitor it is on, and that becomes the app's most recent spot.
- Rules are rebuilt when a monitor is connected, and after any spot changes.

## Limitations

- Spots are per window class, not per window. Two windows of the same app that you want in different places share one spot (the one you moved last).
- Two identical monitors without serial numbers in their descriptions can't be told apart, so they share spots.
- Apps that resize themselves after opening may not land exactly where you left them.
- It only acts on Omarchy's floating workspaces. Windows you float by hand on a tiled workspace aren't tracked.

## Notes for hacking on it

- Don't name anything in `~/.local/state/` with a `.lua` extension that matches a module name. Omarchy puts `~/.local/state/?.lua` ahead of `~/.config/?.lua` on Lua's `package.path`, so it would silently replace the module. That's why the state file ends in `.state`.
- Never dispatch window moves or resizes from a `window.open_early` handler. Hyprland 0.56 aborts, because the window has no layout target yet. Use rules instead.

## License

[MIT](LICENSE)
