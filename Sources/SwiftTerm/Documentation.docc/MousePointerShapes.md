# Mouse pointer shapes

Let terminal applications select a native pointer shape with OSC 22.

The core implements the
[Kitty OSC 22 pointer-shapes protocol](https://sw.kovidgoyal.net/kitty/pointer-shapes/)
with a bounded 16-entry stack per screen (normal and alternate), capability
queries, and the CSS `none` extension for hiding the native pointer.

Since `none` is an extension to the Kitty list, applications should query
support before using it:

```sh
# Query support; an implementing host replies with OSC 22 ; 1 ST.
printf '\033]22;?none\033\\'
# Push a hidden pointer over the application's previous shape.
printf '\033]22;>none\033\\'
# Restore that shape.
printf '\033]22;<\033\\'
```

## Supported shapes and aliases

``MousePointerShape`` defines all 34 standard Kitty/W3C CSS pointer shapes plus
`none` (35 cases total):

- `default`, `context-menu`, `help`, `pointer`, `progress`, `wait`, `cell`,
  `crosshair`, `text`, `vertical-text`, `alias`, `copy`, `move`, `no-drop`,
  `not-allowed`, `grab`, `grabbing`, `all-scroll`
- `col-resize`, `row-resize`, `n-resize`, `e-resize`, `s-resize`, `w-resize`,
  `ne-resize`, `nw-resize`, `se-resize`, `sw-resize`, `ew-resize`, `ns-resize`,
  `nesw-resize`, `nwse-resize`
- `zoom-in`, `zoom-out`
- `none` (``MousePointerShape/hidden``, CSS extension)

The core also accepts the 22 xterm/foot legacy aliases when parsing sets,
pushes, and queries:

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

Names are validated against raw ASCII `a-z`, `0-9`, `_`, and `-` bytes; invalid
entries in a comma-separated list do not discard valid sibling items. Query
replies for `__current__`, `__default__`, and `__grabbed__` always use the
canonical CSS name (or `0` when unsupported or unset), and always use a 7-bit
introducer (`ESC ] 22 ;`) terminated with BEL if the request ended with BEL or
two-byte ST (`ESC \`) otherwise.

## Stack, placeholder, and payload rules

- **Stack depth and placeholders:** Each screen holds up to 16 entries; pushing
  onto a full stack removes the bottom entry. Pushing (`>a,b,c`) an unknown,
  empty, or host-unsupported name—or an empty push (`OSC 22 ; > ST`)—pushes a
  `nil` placeholder ("use the host's usual pointer") so stack depth stays exact
  and subsequent pops (`<`) restore the previous shape.
- **Set and empty-set:** Setting (`=name` or `name`) replaces the top entry (or
  pushes onto an empty stack) when a single supported name is given; multiple
  names, unknown names, or unsupported names are ignored. An empty set
  (`OSC 22 ; ST`, `OSC 22 ; = ST`, or bare `OSC 22 ST`) replaces only the top
  entry with `nil` (no-op on an empty stack), preserving entries pushed by outer
  programs.
- **Empty query:** `OSC 22 ; ? ST` replies with `0`.
- **Payload bound:** OSC 22 payloads larger than 4 KiB (4096 bytes) are ignored
  without replying or mutating state.
- **Precedence:** Registered OSC 22 handlers (`registerOscHandler(code: 22)`)
  retain precedence over the built-in handler.

## Screen lifetime and resets

Pointer shape state is separate for the normal and alternate screens and is
independent of mouse reporting and of the text caret.

- **Alternate screen lifetime:** Leaving the alternate screen with DECSET modes
  `1047l` or `1049l` clears the alternate screen's pointer stack, and entering
  `1049h` also clears any residual alternate-screen stack. Legacy mode `47`
  preserves the alternate screen's contents and pointer stack across `47l`/`47h`.
- **Full reset (RIS):** Clears both stacks before returning to the normal screen
  and notifies the delegate at most once.
- **Soft reset and shell prompts:** DECSTR (`CSI ! p`) and OSC `133;A` do not
  clear pointer shapes.
- **Host/process reset:** Call ``Terminal/resetMousePointerShapes()`` (holding
  `terminalLock`) or ``TerminalView/resetMousePointerShapes()`` after a child or
  remote process exits. `LocalProcessTerminalView` and `HeadlessTerminal` call
  this automatically on process termination.

## Host support

| Host | Supported shapes | Notes |
|---|---|---|
| macOS (`TerminalView`) | All 35 shapes (macOS 11+) | Uses system cursors (including macOS 15 `.frameResize`/`.columnResize`/`.rowResize`/`.zoomIn`/`.zoomOut`), outlined custom cursors where AppKit has none, and a view-scoped transparent `NSCursor` for `none`. Active local selection drags, Option block-selection preview, and Shift bypass restore the visible pointer. |
| iPadOS (`TerminalView`) | `none`, `default`, `text`, `vertical-text`, `crosshair`, `cell`; plus all 14 resize shapes, `move`, and `all-scroll` on iOS 15+ | Wired through `UIPointerInteraction` (`regionFor`/`styleFor` and `UIPointerAccessory.arrow`). Local selection drags and held hardware Shift override `none`. |
| Web / WASM (`SwiftTermWebWasm` + `TerminalInputController`) | All 35 shapes | Emits host event kind 15 (`pointerShape`), packs the active shape index into `swiftterm_terminal_pointer_modes` (`InputState.pointerShape`), and updates `surface.style.cursor` while keeping local selection drags and Shift visible. |
| visionOS, tvOS, headless | None (default `false`) | Never claim to hide or change a native pointer. |

Custom hosts opt in by implementing
``TerminalDelegate/supportsMousePointerShape(source:shape:)`` (called under
`terminalLock`, without touching UI state) and applying the copied
``Terminal/mousePointerShape`` from
``TerminalDelegate/mousePointerShapeChanged(source:)`` on their UI thread. On
macOS and iOS/visionOS, the lock-free copied state is available as
``TerminalView/currentMousePointerShape``.
