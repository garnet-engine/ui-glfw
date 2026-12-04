# Garnet UI GLFW

Create `Garnet::UI::GLFWInput.new(window, router)` after opening a GLFW
window. Poll events on the host owner, and call `router.present` after
presenting the corresponding UI frame. The adapter handles cursor, click,
wheel, focus, tab navigation and committed text. Call `close` before
destroying the window to detach its callbacks.

Focused text fields accept platform clipboard and undo shortcuts. Use
Command or Control with A, C, X, V and Z. Shift-Z or Control-Y redoes an edit.
GLFW forwards committed characters. The router also accepts preedit from
native host adapters that supply it.

Pass `on_unhandled_key:` to route unclaimed keys to application code without
replacing the GLFW key callback. Text focus and presented modals reserve
unclaimed presses for the UI. Each forwarded press receives a release,
including on window blur or adapter close. Applications with polled controls
can check `router.captures_keyboard?` before applying keyboard movement.

The adapter keeps `router.modifiers` current from the modifiers GLFW
reports, so UI pointer events answer `shift?`, `alt?` and `primary?`. A
focused `UI::KeyInputHandler` (a canvas widget) gets every key first,
releases included; keys it doesn't claim continue to focus navigation and
then `on_unhandled_key`, so editor shortcuts still work while it has focus.
Unclaimed Command/Control-C, -X and -V presses reach its clipboard methods.
`mouse_button_event` and `key_event` accept recorded input as well as the
native callbacks.

## Pens and pressure

Pointer events carry the device in `Event#pointer` (pressure, tilt, eraser,
proximity). A mouse presses with pressure 1 while its left button is held
and 0 otherwise, as `Input::Devices` reports it. The adapter installs the
native pen hook of `garnet-platform-glfw` (`Platform.install_pen`: an AppKit
event monitor on macOS, `WM_POINTER` on Windows; Linux reports pens as
mice), so a tablet pen's pressure and tilt reach the router with GLFW's
cursor moves and button presses. A pen that changes pressure or tilt
without moving sends a zero-delta move, and a pen leaving the tablet sends
one out-of-range move (`in_range?` false, pressure 0). Pass `pen: false` to
skip the hook. The adapter is the hook's `Platform::PenSink`, so
`pen_sample` and `pen_left` also accept recorded pen input.

## Modifiers after focus changes

Losing focus clears the held modifiers. Keys pressed or released while
another window has focus never reach GLFW's callbacks, so regaining focus
(`focus_event(true)`, which the native callback calls) reads Shift,
Control, Alt and Super, left and right, from GLFW's key state
(`resync_modifiers`). GLFW keeps no queryable Caps Lock or Num Lock state,
so those keep the last value a key or button event reported (GLFW reports
them only with its `LockKeyMods` input mode on). The resynced modifiers are
not forwarded to `devices:` as key presses: gameplay sees them with the
next key event, as `Input::Devices` drops input from other windows.

Every mouse button reaches the router. The primary button presses, focuses
and clicks; right, middle and the others go to UI listeners that ask for
them (`Interaction#on(:pointer_down, button: :middle)`, or `button: nil` for
all), with `Event#button` and the modifiers set. A right press also opens a
context menu unless a listener prevents it. Right- and middle-drag cameras
listen to these events, so the adapter has no mouse host callbacks.

Files dropped on the window from Finder or Explorer go to
`router.drop_files` at the pointer: the `UI::Droppable` there that accepts
`UI::DragPayload::FILES` gets a `Drop` event with their paths. Pass
`on_unhandled_drop:` for drops nothing took; `drop_event(paths, x, y)`
replays a drop. Drags inside the window (`UI::Draggable`) need nothing
from the adapter: they are pointer events.

Call `poll_gamepad(joystick)` once per frame for the controller selected by the
application. D-pad presses move spatial focus and the primary button activates
the focused element. No polling runs inside the native callbacks.

When the application already polls controllers, pass its selected normalized
pad to `input.route_gamepad(pad)`. This accepts the same device instance
gameplay reads. A handled navigation, activation, or escape press stays
claimed until release. Outside GLFW, require `garnet-ui/gamepad` and call
`router.route_gamepad(pad)` directly.

For keyboard gameplay bindings, pass `actions:` and optionally
`keyboard_device:` to the constructor. Bind keys with their GLFW enum value.
Unclaimed transitions and synthesized releases go to that action map.
Pass `on_blur: -> { pads.blur }` when the application owns a pad registry.

## Sharing input with gameplay

This adapter owns the window's input callbacks, so don't install your own
`on_key` beside it. Pass `devices: Garnet::Input::Devices` and unclaimed key
transitions (plus synthesized releases on blur or close) and focus changes
reach that `Devices` as neutral `Input::Key`s for gameplay. New applications
should use `Garnet::App::Desktop` with the UI plugin (`garnet-ui/plugin`)
instead: the host feeds `Input::Devices` once and the UI claims input first
through `Devices#intercept`.
