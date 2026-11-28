-- Floating workspaces: remember each app's floating size and position, per
-- monitor.
--
-- Omarchy's floating mode opens every window at the same size in the middle of
-- its monitor. This keeps track of where each app's window was on each monitor
-- (by window class, relative to the monitor) and puts it back there the next
-- time that app opens on a floating workspace on that monitor. On a monitor
-- where the app has no spot of its own yet, the spot it was last given anywhere
-- is used, shrunk and moved to fit.
--
-- Only a window that was moved or resized after it opened updates the saved
-- spot. A copy left where it opened (including the offset copies below) never
-- overwrites it. Changes are picked up when a window closes, and checked every
-- few seconds in case it never gets the chance (a logout, a crash).
--
-- Monitors are told apart by their description (make, model, serial), so a
-- spot stays with the monitor when it moves to another port or dock. Monitors
-- with no description, or two identical ones without serials, fall back to the
-- connector name or share a spot.
--
-- Saved to ~/.local/state/hypr/floating-windows.state. To forget an app, close
-- it, delete its entry there, and run `hyprctl reload`. (Not a .lua name:
-- Omarchy puts ~/.local/state/?.lua ahead of ~/.config/?.lua on package.path,
-- so a state/hypr/floating-geometry.lua would be loaded by
-- require("hypr.floating-geometry") in place of this file.)
--
-- The restore rules match Omarchy's "omarchy-mode-opened" tag, which its open
-- rule gives only the windows the mode floats. So apps that float on their own
-- (float rules, dialogs) and every tiled workspace are left alone, and the
-- mode's own rules decide which workspaces count as floating.
--
-- Must load AFTER default.hypr.toggles: when two rules both set a window's size
-- and position, the one registered later wins.
--
-- Never dispatch window moves or resizes from a window.open_early handler:
-- Hyprland 0.56 aborts (the window has no layout target yet). Rules only.

local STATE_DIR = (os.getenv("XDG_STATE_HOME") or ((os.getenv("HOME") or "") .. "/.local/state")) .. "/hypr"
local STATE_FILE = STATE_DIR .. "/floating-windows.state"
local WORKSPACE_TAG = "omarchy-floating-workspace"
local OPENED_TAG = "omarchy-mode-opened"
local RULE_PREFIX = "floating-geometry-"
local POLL_MS = 5000
-- Wait this long after a window opens before noting where it landed, so the
-- open rules have been applied.
local SETTLE_MS = 300
-- A second window of an app already open on the same monitor steps down and
-- right from the first, so it does not land exactly on top of it.
local STEP = 32
local MIN_SIZE = 80

-- This file runs again on every config reload. In case Hyprland carries the Lua
-- state over, the previous run's handlers and timer are removed first.
local state = _G.__floating_geometry or {}
_G.__floating_geometry = state

for _, subscription in ipairs(state.subscriptions or {}) do
  pcall(function() subscription:remove() end)
end
if state.timer then
  pcall(function() state.timer:set_enabled(false) end)
end
state.subscriptions = {}
-- Window address -> geometry it had when it opened (or when last saved).
state.baseline = {}

-- A monitor's key is also the body of its rule selector, m[<key>].
local function monitor_key(monitor)
  local desc = monitor and monitor.description
  if type(desc) == "string" and desc ~= "" and not desc:find("[%]%[]") then
    return "desc:" .. desc
  end
  return monitor and monitor.name
end

local function monitors_by_name()
  local by_name = {}
  for _, monitor in ipairs(hl.get_monitors()) do
    by_name[monitor.name] = monitor
  end
  return by_name
end

local function valid_geometry(g)
  return type(g) == "table" and tonumber(g.x) and tonumber(g.y) and tonumber(g.w) and tonumber(g.h)
end

-- Saved file: class -> { last = <monitor key>, monitors = { [key] = {x, y, w, h} } }.
-- The first version stored one { x, y, w, h, monitor = <connector name> } per
-- class; those are converted on load.
local function load_saved()
  local chunk = loadfile(STATE_FILE, "t", {})
  if not chunk then
    return {}
  end
  local ok, data = pcall(chunk)
  if not ok or type(data) ~= "table" then
    return {}
  end

  local by_name = monitors_by_name()
  local saved = {}
  for class, entry in pairs(data) do
    if type(class) == "string" and type(entry) == "table" then
      if type(entry.monitors) == "table" then
        local monitors = {}
        for key, g in pairs(entry.monitors) do
          if type(key) == "string" and valid_geometry(g) then
            monitors[key] = { x = g.x, y = g.y, w = g.w, h = g.h }
          end
        end
        if next(monitors) then
          local last = monitors[entry.last] and entry.last or next(monitors)
          saved[class] = { last = last, monitors = monitors }
        end
      elseif valid_geometry(entry) then
        local name = entry.monitor or ""
        local key = by_name[name] and monitor_key(by_name[name]) or name
        saved[class] = { last = key, monitors = { [key] = { x = entry.x, y = entry.y, w = entry.w, h = entry.h } } }
      end
    end
  end
  return saved
end

-- Every change is written straight away, so the file is always current, and
-- reading it on each load lets a hand edit take effect with `hyprctl reload`.
state.saved = load_saved()

local function sorted_keys(map)
  local keys = {}
  for key in pairs(map) do
    table.insert(keys, key)
  end
  table.sort(keys)
  return keys
end

local function write_saved()
  os.execute(string.format("mkdir -p %q", STATE_DIR))

  local lines = { "-- Floating window sizes/positions per monitor, written by ~/.config/hypr/floating-geometry.lua", "return {" }
  for _, class in ipairs(sorted_keys(state.saved)) do
    local entry = state.saved[class]
    table.insert(lines, string.format("  [%q] = {", class))
    table.insert(lines, string.format("    last = %q,", entry.last or ""))
    table.insert(lines, "    monitors = {")
    for _, key in ipairs(sorted_keys(entry.monitors)) do
      local g = entry.monitors[key]
      table.insert(lines, string.format("      [%q] = { x = %d, y = %d, w = %d, h = %d },", key, g.x, g.y, g.w, g.h))
    end
    table.insert(lines, "    },")
    table.insert(lines, "  },")
  end
  table.insert(lines, "}")

  local tmp = STATE_FILE .. ".tmp"
  local file = io.open(tmp, "w")
  if not file then
    return
  end
  file:write(table.concat(lines, "\n"), "\n")
  file:close()
  os.rename(tmp, STATE_FILE)
end

local function regex_escape(text)
  return (text:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?{}|\\]", "\\%0"))
end

local function safe_name(text)
  return (text:gsub("[^%w%._-]", "_"))
end

local function has_tag(window, wanted)
  local tags = window.tags
  if type(tags) == "string" then
    tags = { tags }
  end
  for _, tag in ipairs(tags or {}) do
    if tag == wanted or tag == wanted .. "*" then
      return true
    end
  end
  return false
end

-- Windows on floating workspaces (not minimized away to a special workspace).
local function floating_windows()
  local windows = {}
  for _, window in ipairs(hl.get_windows({ tag = WORKSPACE_TAG })) do
    local id = window.workspace and tonumber(window.workspace.id)
    if id and id >= 1 then
      table.insert(windows, window)
    end
  end
  return windows
end

local function find_window(address)
  for _, window in ipairs(hl.get_windows()) do
    if window.address == address then
      return window
    end
  end
end

local function open_count(class, monitor_name)
  local count = 0
  for _, window in ipairs(floating_windows()) do
    if window.class == class and window.monitor and window.monitor.name == monitor_name then
      count = count + 1
    end
  end
  return count
end

-- Point the app's rule for each connected monitor at its saved spot there (or
-- its last spot anywhere). Size and position are clamped to the area the bar
-- and other panels leave free, so a spot from a larger monitor still fits.
local function sync_rules(class)
  local entry = class and state.saved[class]
  if not entry then
    return
  end

  for _, monitor in ipairs(hl.get_monitors()) do
    local key = monitor_key(monitor)
    local g = entry.monitors[key] or entry.monitors[entry.last]
    if key and g then
      local r = monitor.reserved or {}
      local left, right = math.floor(tonumber(r.left) or 0), math.floor(tonumber(r.right) or 0)
      local top, bottom = math.floor(tonumber(r.top) or 0), math.floor(tonumber(r.bottom) or 0)
      local step = (open_count(class, monitor.name) % 5) * STEP
      local w = string.format("min(%d,monitor_w-%d)", g.w, left + right)
      local h = string.format("min(%d,monitor_h-%d)", g.h, top + bottom)

      hl.window_rule({
        name = RULE_PREFIX .. safe_name(class) .. "@" .. safe_name(key),
        enabled = true,
        match = { class = "^" .. regex_escape(class) .. "$", tag = OPENED_TAG, workspace = "m[" .. key .. "]" },
        size = w .. " " .. h,
        move = string.format("max(%d,min(%d,monitor_w-%d-%s)) max(%d,min(%d,monitor_h-%d-%s))",
          left, g.x + step, right, w, top, g.y + step, bottom, h),
      })
    end
  end
end

local function sync_all()
  for class in pairs(state.saved) do
    sync_rules(class)
  end
end

-- The geometry worth saving for a window, or nil for one that is not a normal
-- floating window on a floating workspace.
local function geometry(window)
  if not window or not window.class or window.class == "" then
    return nil
  end
  if not window.floating or (window.fullscreen or 0) ~= 0 then
    return nil
  end
  if not has_tag(window, WORKSPACE_TAG) then
    return nil
  end

  local id = window.workspace and tonumber(window.workspace.id)
  local monitor, at, size = window.monitor, window.at, window.size
  if not (id and id >= 1 and monitor and at and size) then
    return nil
  end

  local g = {
    x = math.floor(at.x - monitor.x),
    y = math.floor(at.y - monitor.y),
    w = math.floor(size.x),
    h = math.floor(size.y),
    key = monitor_key(monitor),
  }
  if not g.key or g.w < MIN_SIZE or g.h < MIN_SIZE then
    return nil
  end
  return g
end

local function same(a, b)
  return a and b and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h and a.key == b.key
end

-- Save a window's spot if it moved or was resized since it opened (or since it
-- was last saved). Returns true when the saved file needs writing.
local function record(window)
  local g = geometry(window)
  if not g then
    return false
  end

  local base = state.baseline[window.address]
  if not base then
    -- Not seen yet (open before this load): only note where it is.
    state.baseline[window.address] = g
    return false
  end
  if same(g, base) then
    return false
  end
  state.baseline[window.address] = g

  local entry = state.saved[window.class] or { monitors = {} }
  state.saved[window.class] = entry
  entry.last = g.key
  entry.monitors[g.key] = { x = g.x, y = g.y, w = g.w, h = g.h }
  return true
end

-- Oldest focus first, so when several windows of an app changed, the one used
-- most recently is saved last and wins.
local function poll()
  local windows = floating_windows()
  table.sort(windows, function(a, b)
    return (a.focus_history_id or math.huge) > (b.focus_history_id or math.huge)
  end)

  local changed = {}
  for _, window in ipairs(windows) do
    if record(window) then
      changed[window.class] = true
    end
  end
  if next(changed) then
    write_saved()
    for class in pairs(changed) do
      sync_rules(class)
    end
  end
end

local function on(event, handler)
  table.insert(state.subscriptions, hl.on(event, function(...)
    local ok, err = pcall(handler, ...)
    if not ok then
      print("floating-geometry: " .. event .. ": " .. tostring(err))
    end
  end))
end

local function later(timeout, fn)
  hl.timer(function()
    local ok, err = pcall(fn)
    if not ok then
      print("floating-geometry: timer: " .. tostring(err))
    end
  end, { type = "oneshot", timeout = timeout })
end

on("window.close", function(window)
  local class, address = window.class, window.address
  if record(window) then
    write_saved()
  end
  state.baseline[address] = nil
  -- Once it is gone, the next window of this app no longer needs stepping.
  later(50, function() sync_rules(class) end)
end)

on("window.open", function(window)
  local class, address = window.class, window.address
  -- The next window of the same app steps on from this one.
  later(50, function() sync_rules(class) end)
  -- Note where it landed, so only a later move or resize gets saved.
  later(SETTLE_MS, function()
    local g = geometry(find_window(address))
    if g then
      state.baseline[address] = g
    end
  end)
end)

on("window.destroy", function(window)
  if window and window.address then
    state.baseline[window.address] = nil
  end
end)

-- A monitor that was not connected at load gets its rules when it appears.
on("monitor.added", function() later(500, sync_all) end)

on("hyprland.shutdown", poll)

state.timer = hl.timer(function()
  local ok, err = pcall(poll)
  if not ok then
    print("floating-geometry: poll: " .. tostring(err))
  end
end, { type = "repeat", timeout = POLL_MS })

-- Windows already open keep where they are as their starting point.
for _, window in ipairs(floating_windows()) do
  local g = geometry(window)
  if g then
    state.baseline[window.address] = g
  end
end

sync_all()
