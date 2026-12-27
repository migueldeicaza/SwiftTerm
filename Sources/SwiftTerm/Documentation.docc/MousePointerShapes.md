# Mouse pointer shapes

Let terminal applications select a native pointer shape with OSC 22.

The core implements the
[Kitty OSC 22 pointer-shapes protocol](https://sw.kovidgoyal.net/kitty/pointer-shapes/).
Each screen has its own 16-entry stack.
The core also adds CSS `none` so an application can hide the native pointer.

Applications should query `none` before use because it extends the Kitty list:

```sh
# Query support; a supporting host replies with OSC 22 ; 1 ST.
printf '\033]22;?none\033\\'
# Push a hidden pointer over the previous shape.
printf '\033]22;>none\033\\'
# Restore the previous shape.
printf '\033]22;<\033\\'
```

## Supported shapes and aliases

``MousePointerShape`` defines 35 cases: the 34 Kitty/W3C CSS shapes plus `none`.

- `default`, `context-menu`, `help`, `pointer`, `progress`, `wait`, `cell`,
  `crosshair`, `text`, `vertical-text`, `alias`, `copy`, `move`, `no-drop`,
  `not-allowed`, `grab`, `grabbing`, `all-scroll`
- `col-resize`, `row-resize`, `n-resize`, `e-resize`, `s-resize`, `w-resize`,
  `ne-resize`, `nw-resize`, `se-resize`, `sw-resize`, `ew-resize`, `ns-resize`,
  `nesw-resize`, `nwse-resize`
- `zoom-in`, `zoom-out`
- `none` (``MousePointerShape/hidden``, CSS extension)

The parser also accepts the 22 xterm and foot legacy aliases:

| Alias | Canonical CSS shape | Alias | Canonical CSS shape |
|---|---|---|---|
| `left_ptr` | `default` | `hand1` | `grab` |
| `question_arrow` | `help` | `right_side` | `e-resize` |
| `hand` | `pointer` | `top_side` | `n-resize` |
| `left_ptr_watch` | `progress` | `top_right_corner` | `ne-resize` |
| `watch` | `wait` | `top_left_corner` | `nw-resize` |
| `cross` | `crosshair` | `bottom_side` | `s-resize` |
| `xterm` | `text` | `bottom_right_corner` | `se-resize` |
| `dnd-link` | `alias` | `bottom_left_corner` | `sw-resize` |
| `dnd-copy` | `copy` | `left_side` | `w-resize` |
| `dnd-move` | `move` | `fleur` | `all-scroll` |
| `dnd-no-drop` | `no-drop` | `crossed_circle` | `not-allowed` |

The parser accepts only ASCII `a-z`, `0-9`, `_`, and `-` bytes in shape names.
One invalid entry in a comma-separated list does not discard valid sibling items.
Query replies for `__current__`, `__default__`, and `__grabbed__` use canonical
CSS names, or `0` when unsupported or unset.
Replies always use a 7-bit introducer (`ESC ] 22 ;`).
They end with BEL if the request ended with BEL, or two-byte ST (`ESC \`)
otherwise.

## Stack, placeholder, and payload rules

- **Stack limit:** Each screen holds up to 16 entries. Pushing onto a full stack
  removes the bottom entry.
- **Placeholders:** Pushing (`>a,b,c`) an unknown, empty, or unsupported name
  pushes a `nil` placeholder. An empty push (`OSC 22 ; > ST`) also pushes one
  `nil` placeholder. Placeholders keep push and pop counts balanced.
- **Set:** Setting (`=name` or `name`) replaces the top entry, or pushes onto an
  empty stack, when the host supports the single name. Multiple names, unknown
  names, and unsupported names do nothing.
- **Empty set:** `OSC 22 ; ST`, `OSC 22 ; = ST`, and bare `OSC 22 ST` replace
  only the top entry with `nil`. On an empty stack, they do nothing. Outer stack
  entries remain intact.
- **Empty query:** `OSC 22 ; ? ST` replies with `0`.
- **Payload cap:** Payloads larger than 4 KiB (4096 bytes) are ignored.
- **Precedence:** Registered OSC 22 handlers (`registerOscHandler(code: 22)`)
  run instead of the built-in handler.

## Screen lifetime and resets

Pointer shape state is separate for the normal and alternate screens.
It is independent of mouse reporting and of the text caret.

- **Alternate screen lifetime:** Leaving the alternate screen with `1047l` or
  `1049l` clears the alternate screen's pointer stack. Switching from the normal
  screen to the alternate screen with `1049h` also clears any leftover
  alternate-screen stack. If the alternate screen is already active, `1049h`
  leaves its stack unchanged. Legacy mode `47` keeps the alternate screen's
  contents and pointer stack across `47l` and `47h`.
- **Full reset (RIS):** Clears both stacks before returning to the normal screen.
  The delegate receives at most one notification.
- **Soft reset and prompts:** DECSTR (`CSI ! p`) and OSC `133;A` do not clear
  pointer shapes.
- **Process exit:** Call ``Terminal/resetMousePointerShapes()`` (holding
  `terminalLock`) or ``TerminalView/resetMousePointerShapes()`` after a child or
  remote process exits. `LocalProcessTerminalView` and `HeadlessTerminal` call
  this automatically on process termination.

## Host support

| Host | Supported shapes | Notes |
|---|---|---|
| macOS (`TerminalView`) | All 35 shapes (macOS 11+) | Uses system cursors, macOS 15 resize and zoom cursors, outlined custom cursors, and a view-scoped transparent cursor for `none`. Selection drags, Option preview, and Shift bypass keep the pointer visible. |
| iPadOS (`TerminalView`) | `none`, `default`, `text`, `vertical-text`, `crosshair`, `cell`; plus 14 resize shapes, `move`, and `all-scroll` on iOS 15+ | Uses `UIPointerInteraction` and iOS 15+ `UIPointerAccessory.arrow`. Local selection drags and uncaptured Shift reveal the beam over `none`. |
| Web / WASM (`SwiftTermWebWasm` + `TerminalInputController`) | All 35 shapes | Emits host event kind 15 (`pointerShape`) and packs the active shape into `swiftterm_terminal_pointer_modes`. `TerminalInputController` updates `surface.style.cursor` and restores the host cursor on reset or dispose. |
| visionOS, tvOS, headless | None (default `false`) | Never claim to change or hide a native pointer. |

Custom hosts opt in with
``TerminalDelegate/supportsMousePointerShape(source:shape:)``.
The core calls this method under `terminalLock`; do not touch UI state inside it.
Apply ``Terminal/mousePointerShape`` on the UI thread when
``TerminalDelegate/mousePointerShapeChanged(source:)`` fires.
On macOS and iOS/visionOS, read ``TerminalView/currentMousePointerShape``
without taking `terminalLock`.
