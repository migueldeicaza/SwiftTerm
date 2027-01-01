# Customizing the Terminal

Configure fonts, colors, cursor style, and input behavior.

## Overview

SwiftTerm's ``TerminalView`` exposes a number of properties for customizing the
terminal's appearance and input handling. This guide covers the most common
customization points available on both macOS and iOS.

## Fonts

Both the macOS and iOS ``TerminalView`` expose a `font` property. Setting it
replaces the font used for rendering terminal text:

```swift
// macOS
terminalView.font = NSFont(name: "SF Mono", size: 14)!

// iOS
terminalView.font = UIFont(name: "Menlo", size: 14)!
```

Under the hood, the view manages a `FontSet` that derives bold, italic, and
bold-italic variants from the base font. If you need to override individual
variants on iOS, use `setFonts(normal:bold:italic:boldItalic:)`.

Call `resetFontSize()` to return to the default font.

### Fallback Fonts

When the primary terminal font lacks a glyph (for example CJK characters, mathematical symbols, or secondary scripts), CoreText normally falls straight through to the system default cascade list. Set ``TerminalView/fallbackFonts`` to insert an ordered list of preferred fallback fonts ahead of the system cascade:

```swift
// macOS
terminalView.font = NSFont(name: "SF Mono", size: 14)!
terminalView.fallbackFonts = [
    NSFont(name: "Hiragino Sans", size: 14)!,
    NSFont(name: "Apple Symbols", size: 14)!,
]

// iOS / visionOS
terminalView.font = UIFont(name: "Menlo", size: 14)!
terminalView.fallbackFonts = [
    UIFont(name: "PingFang SC", size: 14)!,
    UIFont(name: "Apple Symbols", size: 14)!,
]
```

``TerminalRenderView/fallbackFonts`` exposes the same property on macOS, iOS, and visionOS when drawing external frames (see <doc:ExternalRendering>).

Key behaviors:

- **Ordered resolution with CoreText shaping:** CoreText searches `fallbackFonts` in order before any caller-supplied `kCTFontCascadeListAttribute` on ``TerminalView/font`` and the OS default cascade list. Multi-scalar grapheme clusters (combining marks, emoji ZWJ sequences, flags, and BiDi text) continue to shape natively through CoreText on both the Core Graphics and Metal renderers.
- **Automatic sizing and style derivation:** Each fallback font is automatically resized to match `font.pointSize`, and matching bold, italic, and bold-italic variants are derived for styled terminal cells. On styled cells, SwiftTerm checks the primary font's regular face before stepping into `fallbackFonts`, and falls back to a fallback font's regular face if it has no bold or italic variant.
- **Preserved across font updates and zoom:** Changing `font`, calling `resetFontSize()` on macOS, or calling `setFonts(normal:bold:italic:boldItalic:)` on iOS keeps the current `fallbackFonts` and reapplies them at the new primary font's point size. Reading `font` returns your unmodified base font, and setting `fallbackFonts = []` restores the original font and any cascade list you attached to it.
- **No terminal resize:** Cell metrics are calculated strictly from the primary font. Updating `fallbackFonts` invalidates renderer caches and redraws immediately without changing the grid dimensions or sending a resize (`SIGWINCH`).
- **Full descriptor support:** Because `fallbackFonts` accepts `NSFont` / `UIFont` instances rather than name strings, fonts registered at runtime with `CTFontManagerRegisterFontsForURL`, variable-font instances, and fonts with custom OpenType feature settings work directly and are distinguished by their full CoreText descriptors.

> Note: ``TerminalView/fallbackFonts`` complements ``TerminalView/glyphFallbackProvider``. Use `fallbackFonts` for general Unicode script and symbol fallback with standard CoreText shaping, and ``TerminalGlyphFallbackProvider`` when you need per-codepoint cell placement policies (such as ``TerminalGlyphPlacementPolicy`` for Nerd Font icons). When both are set, a glyph claimed by `glyphFallbackProvider` that is missing from the primary style face is still handled by the provider ahead of `fallbackFonts`.

## Colors

### Foreground and Background

The view-level native colors control the default foreground and background:

```swift
terminalView.nativeForegroundColor = NSColor.white   // or UIColor.white
terminalView.nativeBackgroundColor = NSColor.black    // or UIColor.black
```

### ANSI Palette

To install custom base ANSI colors on a view, use
``TerminalView/installColors(_:)``.
The array must contain exactly 16 ``Color`` values. SwiftTerm derives entries
16 through 255 from these colors and the selected ANSI 256 strategy:

```swift
terminalView.installColors(myCustomPalette)
```

### Selection and Cursor Colors

```swift
terminalView.selectedTextBackgroundColor = NSColor.systemBlue.withAlphaComponent(0.3)
terminalView.caretColor = NSColor.systemGreen
terminalView.caretTextColor = NSColor.black  // optional: text color under cursor
```

### Progress Bar Color

The OSC 9;4 progress bar follows the system accent color unless the host picks
one, which keeps it in step with a themed terminal. The error and paused states
keep their system red and orange either way:

```swift
terminalView.progressBarColor = NSColor.systemPurple  // nil restores the accent color
```

## Cursor Style

The cursor style is typically controlled by the remote application via escape
sequences, but you can set an initial style through ``TerminalOptions``:

```swift
let options = TerminalOptions(cursorStyle: .steadyBar)
```

Available styles in ``CursorStyle``:
- `blinkBlock`, `steadyBlock`
- `blinkUnderline`, `steadyUnderline`
- `blinkBar`, `steadyBar`

## Input Behavior

### Option as Meta Key

On macOS, the Option key normally inserts special characters. Setting
`optionAsMetaKey` to `true` makes it send an ESC prefix instead, which is
essential for terminal applications like Emacs that rely on the Meta key:

```swift
terminalView.optionAsMetaKey = true
```

With it `false`, the key goes to the OS, which composes whatever the keyboard
layout puts behind it (Option+Q is `@` on a Turkish layout). The layout composes
nothing for the arrows, Home, End, the function keys, Enter, Tab and Backspace,
so `optionAsMetaKeyForFunctionalKeys` keeps Option as Meta on those keys alone:
Option+Left still moves a word back while Option+Q still types `@`, which is
what iTerm2 does when its Option key is set to "Normal":

```swift
terminalView.optionAsMetaKey = false
terminalView.optionAsMetaKeyForFunctionalKeys = true
```

Many keyboard layouts put common terminal characters behind Option (Option+7 is
`|` on a Norwegian layout). `optionAsMetaSide` makes one Option key Meta and
gives the other one to the layout, so the user has the two functions:

```swift
terminalView.optionAsMetaKey = true
terminalView.optionAsMetaSide = .left   // right Option types layout characters
terminalView.optionAsMetaKeyForFunctionalKeys = true
```

On iOS with an external keyboard, `optionAsMetaKey` and
`optionAsMetaKeyForFunctionalKeys` are available too. The iOS view also supports
toggling `optionAsMetaKey` at runtime with Option-Command-O.

### Mouse Reporting

By default the view forwards mouse events to the terminal. Set
`allowMouseReporting` to `false` to disable this and let the view handle mouse
events natively (selection only):

```swift
terminalView.allowMouseReporting = false
```

On iOS and iPadOS, add `UIApplicationSupportsIndirectInputEvents` (`YES`) to
your app's `Info.plist` so UIKit delivers mouse and trackpad clicks as indirect
pointer events rather than emulated touch events. Without that key, primary-button
pointer drags cannot be distinguished from direct finger drags and will not send
held-button drag tracking (modes 1000/1002/1003).

### Backspace Behavior

Some systems expect Backspace to send `Control-H` (0x08) rather than DEL (0x7f).
Toggle this with:

```swift
terminalView.backspaceSendsControlH = true
```

## Link Reporting and Link Activation

SwiftTerm's Apple terminal views can resolve links from two sources:

- **Explicit links**: OSC 8 hyperlink payloads emitted by the terminal app.
- **Implicit links**: URL-like text detected directly from rendered terminal content.

Use ``LinkReporting`` via `linkReporting` to control which source is used during
view-level link tracking:

```swift
terminalView.linkReporting = .none      // Disable link tracking
terminalView.linkReporting = .explicit  // Track OSC 8 links only
terminalView.linkReporting = .implicit  // Default: explicit first, then implicit fallback
```

Important: `.implicit` means "explicit + implicit fallback", not "implicit only."

Link activation is also gated by `linkHighlightMode`. The reporting mode chooses
how links are discovered during tracking, while highlight mode decides whether a
click/tap is allowed to open the link.

### Touch Link Activation (iOS and visionOS)

A finger cannot hover, so the `linkHighlightMode` rules apply only to pointer
clicks. `touchLinkActivation` sets what a touch on a link does:

```swift
terminalView.touchLinkActivation = .tap   // Default: a tap on a link opens it
terminalView.touchLinkActivation = .none  // A tap on a link acts as a tap on text
```

With `.none`, use `linkRequest(at:)` to find the link under a point and show
your own menu or use your own gesture:

```swift
if let request = terminalView.linkRequest(at: location) {
    // Show "Open Link" and "Copy Link", then for example:
    terminalView.terminalDelegate?.requestOpenLink(source: terminalView, request: request)
}
```

### Link Color

By default a highlighted link is underlined in its own text color. Set
`linkColor` to draw every highlighted link, explicit or implicit, in one color
instead; set it back to `nil` to restore the default:

```swift
terminalView.linkColor = NSColor.systemBlue
```

To color only the underline while keeping the text and strikethrough colors,
set `linkUnderlineColor` (`NSColor?` on macOS, `UIColor?` on iOS):

```swift
terminalView.linkUnderlineColor = NSColor.systemCyan
```

`linkUnderlineColor` takes precedence over `linkColor` for highlighted link
underlines, including OSC 8 and implicit links. Its default, `nil`, preserves
`linkColor` behavior (or the cell foreground when both are `nil`). It leaves
non-link decorations unchanged. Selection colors take precedence over both.

### What happens when the user activates a link

Set `TerminalOptions.enableOsc8Hyperlinks` to `false` to disable OSC 8 hyperlinks
at startup. Set `terminalView.enableOsc8Hyperlinks` to change this while the
terminal runs. The setting also hides links already in the buffer. Implicit URL
and path detection remain available.

When a click/tap lands on an active link, ``TerminalView`` calls
``TerminalViewDelegate/requestOpenLink(source:request:)`` with a
``TerminalLinkRequest``.

- `request.link` is the text from the terminal output, unchanged. It can be a
  relative path, a path with a `:line` or `:line:column` suffix, or a URL with
  any scheme. Treat it as untrusted data.
- `request.isExplicit` is true for an OSC 8 hyperlink. The program chose its
  target, and the target can be different from the visible text. It is false
  for a link that SwiftTerm detected in the visible text.
- `request.params` contains the key/value pairs of an OSC 8 hyperlink. It is
  empty for detected links.
- On macOS, `request.openDefault(_:)` checks the link before it opens it with
  `NSWorkspace`. HTTP and HTTPS links need a host. Mail links need an address.
  Custom URL schemes require confirmation, with Cancel as the default. Local
  files must exist and must not be executable files, scripts, applications, or
  other active content. The check resolves symbolic links and rejects remote
  file hosts. OSC 8 targets must have a scheme, unless `resolveLocalLink`
  resolves them; detected paths can become file URLs. Alerts show as a sheet
  on the window of the view.
- When `resolvesLinksAgainstShellDirectory` is true, a detected relative path
  resolves against the shell's directory, when the shell reports it with OSC 7.
  Without OSC 7, or when the property is false, a relative path resolves
  against the directory of the application. When OSC 7 names a different host,
  detected paths are remote files, and SwiftTerm does not open them, with
  either value of the property.
- OSC 7 is terminal output, so it cannot prove that the session is local. A
  remote program can report a `file://localhost/...` directory. The property is
  false by default. `LocalProcessTerminalView` sets it to true. Keep it false
  for a view that shows a remote session. A local shell can still start a
  remote session, for example with ssh; SwiftTerm cannot see that.
- On macOS, override `resolveLocalLink(_:shellDirectory:)` in a `TerminalView`
  subclass when the host knows where the session's files are, for example in
  a container or a project directory. The view gives it each explicit or
  detected path, as the terminal output has it, such as `main.swift:12` or
  `~/notes.txt`, plus the local OSC 7 directory as a `URL?` (nil when there is
  none). The directory is given even when `resolvesLinksAgainstShellDirectory`
  is false. The host decides how to use it; OSC 7 cannot prove that the
  session is local. The method returns one of these:
  - `.file(url)`: open this file. Remove a source-location suffix first. The
    file still goes through the checks above. To open at a line or column,
    implement `requestOpenLink(source:request:)`.
  - `.blocked`: do not open the link.
  - `.useDefault`: use the default policy, as if there was no override. Return
    it for the paths that the host does not know.

  The view does not call it for URLs, for text with unsafe characters, or when
  OSC 7 names a different host. It runs on the main actor, also for the
  pointer over a link and for the OSC 8 preview, so it must be fast. It must
  not call `withTerminal`, because `isAllowedByDefaultPolicy(_:)` can run while
  the terminal lock is held. The pointer and the preview keep the answer while
  they stay on the link, or until the shell directory changes. When the
  answers change for another reason, call `invalidateLocalLinkResolution()`.
  A click always resolves and checks the target again.
- If your delegate opens links that the default policy blocks, override
  `pointerShowsHand(overLink:isExplicit:)` to return true for them. The
  pointer then shows the hand, and the preview shows the original target
  without a blocked mark.
- A custom delegate can give `openDefault` a rewrite of the link. For an OSC 8
  target, a rewrite must be a URL with a scheme, such as a `file://` URL.
  It can call `openDefault` later, for example after an async step. Nothing
  opens if the view is gone or if OSC 8 links were disabled.
- `openDefault` resolves a relative path when you call it. If you keep a request
  and the shell changes directory before that call, the path can resolve to a
  different file. Resolve it first and pass an absolute path to `openDefault`
  when it must refer to the file at click time.
- On iOS/visionOS, implement `requestOpenLink(source:request:)` to handle link
  taps (for example, with `UIApplication.open`). Without an implementation, a
  tap on a link does nothing. Check the scheme before you open the link.

### Migrate a macOS link delegate

An existing `requestOpenLink(source:link:params:)` implementation still runs
through the default implementation of the new method. On macOS, the old method
receives a checked, absolute URL. It does not receive the original text or
`isExplicit`. For example, `main.swift:12` can arrive as a `file://` URL without
the line number. Move to `requestOpenLink(source:request:)` if your app must
resolve a path or open a file at a line number.

For a `LocalProcessTerminalView` subclass, handle only the links that need your
app's own opener. Send other links to SwiftTerm's default opener:

```swift
override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
    if !request.isExplicit, handleSourceLocation(request.link) {
        return
    }
    request.openDefault()
}
```

Here, `handleSourceLocation(_:)` is a method supplied by your app. It must check
the path before it opens a file. A terminal program can print a path or set an
OSC 8 target that points to an unexpected file or application. If your code
opens a link itself, SwiftTerm's default check does not run. Calling
`openDefault()` checks and opens the link; it does not return a checked URL for
another opener. An override that neither opens the link nor calls
`openDefault()` leaves the click without an action.

``TerminalViewDelegate/requestOpenLink(source:link:params:)`` is deprecated.
The default implementation of the new method calls it. On macOS, it gets the
link only after the check, as an absolute URL with a canonical path for local
files. On iOS/visionOS, it gets the original link.

### macOS behavior

- Tracking is driven by AppKit mouse movement.
- The default highlight mode is `.hoverWithModifier`, so holding Command while
  hovering enables link preview/highlighting and Command-click opens links.
- If you switch to `.hover`, link activation does not require Command.
- `.always` and `.alwaysWithModifier` only activate explicit OSC 8 links.
- Link previews escape invisible characters, directional controls, and line
  breaks. File previews show the canonical path.

### iOS and visionOS behavior

- Tracking is driven by `UIPointerInteraction` (iOS 13.4+) and
  `UIHoverGestureRecognizer` (iOS 13+).
- The default highlight mode is `.hover`.
- Single tap opens links only when the current `linkHighlightMode` considers the
  link active/visible.
- For modifier-based modes (`.hoverWithModifier`, `.alwaysWithModifier`),
  activation requires the Command key from a hardware keyboard.

## Terminal Options

``TerminalOptions`` controls engine-level settings. Create a custom options struct
and pass it when constructing a ``Terminal`` or ``HeadlessTerminal``:

```swift
let options = TerminalOptions(
    cols: 120,
    rows: 40,
    scrollback: 10_000,
    tabStopWidth: 4,
    cursorStyle: .steadyBar,
    termName: "xterm-256color",
    ansi256PaletteStrategy: .base16Lab
)
```

BiDi left/right arrow swapping requires opt-in. Set its initial value when you
create the terminal, or change the live terminal state later:

```swift
let options = TerminalOptions(initialBidiArrowKeySwap: true)
let terminal = Terminal(delegate: delegate, options: options)

terminal.bidiArrowKeySwap = false
```

A terminal reset restores `initialBidiArrowKeySwap`. Terminal applications can
also change the live state with DEC private mode 1243.

For the full bidirectional text support — presentation modes, escape
sequences, and the rendering pipeline — see <doc:BiDi>.

Key options:

| Property | Default | Description |
|----------|---------|-------------|
| `cols` / `rows` | 80 / 25 | Initial terminal dimensions |
| `scrollback` | 500 | Number of lines in the scrollback buffer |
| `tabStopWidth` | 8 | Tab stop interval |
| `termName` | `"xterm-256color"` | Value reported for `TERM` |
| `cursorStyle` | `.blinkBlock` | Initial cursor appearance |
| `screenReaderMode` | `false` | Accessibility mode |
| `enableSixelReported` | `true` | Advertise Sixel support to applications |
| `initialBidiState` | implicit, autodetect, LTR | BiDi state for new paragraphs after startup or reset |
| `maximumBidiParagraphRows` | `120` | Maximum rows processed as one BiDi paragraph |
| `initialBidiArrowKeySwap` | `false` | Initial state for BiDi left/right arrow swapping |
| `kittyGraphics` | 10 MB per screen, direct media only | Kitty storage and local-media policy |
| `ansi256PaletteStrategy` | `.base16Lab` | 256-color palette generation strategy |
| `enableRectangularAreaChecksum` | `true` in debug builds, `false` in release builds | Answer DECRQCRA with the real checksum of the screen |

The `.base16Lab` and `.base16LabHarmonious` strategies are based on the
palette-generation write-up by
[Jake Stewart](https://gist.github.com/jake-stewart/0a8ea46159a7da2c808e5be2177e1783).

Use `.base16Lab` to keep the generated cube and grayscale ramp ordered dark to
light even on light themes. Use `.base16LabHarmonious` to preserve the theme's
native background-to-foreground direction instead.

### Screen Checksums (DECRQCRA)

DECRQCRA (Request Checksum of Rectangular Area, `CSI Pi ; Pg ; Pt ; Pl ; Pb ; Pr * y`)
asks the terminal for a checksum of the text in a rectangle of the screen.
Test suites such as esctest and vttest use it to examine the screen.

> Warning: An application can use DECRQCRA to screen-scrape the terminal. It
> can request the checksum of one cell at a time and get the text of each cell.
> This can expose text that a different program wrote, for example output from
> before an `ssh` session started, or a password prompt that echoes input.

For this reason, SwiftTerm computes the checksum only when
`enableRectangularAreaChecksum` is true. The default is true in debug builds and
false in release builds. When it is false, the terminal answers each request
with a checksum of `0000`, so an application that waits for a response does not
stop. The ``TerminalDelegate/isProcessTrusted(source:)`` check also applies.

Set the initial value in ``TerminalOptions``, or change the live value on the
terminal or the view. A change takes effect at the next request:

```swift
let options = TerminalOptions(enableRectangularAreaChecksum: true)

terminal.enableRectangularAreaChecksum = false
terminalView.enableRectangularAreaChecksum = true
```

## Rendering Options

The view supports a few additional rendering flags:

```swift
// Use SwiftTerm's built-in box-drawing and block-element glyphs
// instead of the font's glyphs (often more accurate)
terminalView.customBlockGlyphs = true
terminalView.antiAliasCustomBlockGlyphs = true

// Use bright colors for bold text (traditional terminal behavior)
terminalView.useBrightColors = true

// Keep explicit bright/256-color foreground indexes without promoting bold
// text to a bright color. Both properties default to true for compatibility.
terminalView.useBrightColors = false
terminalView.collapseBrightColorsToBase = false

// Darken or lighten text that falls below a WCAG contrast ratio against
// its background, such as colors a program picked for a dark theme shown
// on a light one. 1, the default, keeps every color as it is.
terminalView.minimumContrastRatio = 4.5
```

### GPU-Accelerated Rendering

On macOS, iOS, and visionOS, you can switch to a Metal-based rendering path
that offloads drawing to the GPU. See <doc:GPURendering> for full details.

```swift
// Enable Metal rendering
try terminalView.setUseMetal(true)

// Choose a buffering strategy
terminalView.metalBufferingMode = .perRowPersistent   // default
terminalView.metalBufferingMode = .perFrameAggregated // for full-screen TUIs

// Choose how monochrome glyph coverage is blended
terminalView.metalTextBlending = .native          // default, matches Core Graphics
terminalView.metalTextBlending = .linearCorrected // even stroke weight across themes

// Check current renderer
if terminalView.isUsingMetalRenderer {
    print("GPU rendering active")
}
```

## Search

On macOS, ``TerminalView`` includes a built-in find bar that integrates with the
standard **Edit > Find** menu (Cmd-F, Next, Previous, and "Use Selection for Find").

If you want to drive search programmatically or supply your own search UI, use the
public helpers on ``TerminalView``:

```swift
terminalView.findNext("term")
terminalView.findPrevious("term", options: SearchOptions(caseSensitive: true))
terminalView.clearSearch()
```

``SearchOptions`` lets you toggle case sensitivity, regex matching, and whole-word
matching.

## Change Notifications

If you need to be notified when specific rows change (for example, to drive a
custom overlay), set `notifyUpdateChanges` to `true` and implement
``TerminalViewDelegate/rangeChanged(source:startY:endY:)``:

```swift
terminalView.notifyUpdateChanges = true
```

## Progress Bar Timeout

The OSC 9;4 progress bar clears itself after 15 seconds without a report, so a
program that dies mid-task does not leave a bar behind. That safety net assumes
reports keep arriving while the work runs: a program that reports once at the
start and once at the end of a long task looks silent in between and loses its
bar halfway through.

``TerminalView/progressReportTimeout`` sets that wait, and `nil` turns it off
for a host that trusts its program to close every bar it opens:

```swift
terminalView.progressReportTimeout = 60   // wait a minute instead
terminalView.progressReportTimeout = nil  // keep the bar until the program removes it
```

Changing it while a bar is on screen restarts the wait from that moment, and
`nil` cancels a wait already running. The default is
``TerminalView/defaultProgressReportTimeout``.

## Session Signals

A host that embeds a terminal usually wants to know what the session is doing —
whether to show a spinner beside its tab, hold back input while a command runs,
or surface a notification the application posted.

``TerminalViewDelegate/progressReport(source:report:)`` is called every time the
view handles an OSC 9;4 progress report, with the report it just applied to the
progress bar. The states mean:

- `set` and `indeterminate`: the application is working, with or without a
  percentage.
- `error`: the work stopped on a failure. The bar stays up, in red, until the
  application removes it or the silence timer runs out.
- `pause`: the work is paused. The bar stays up, in orange, until the application resumes
  or removes it, or the silence timer runs out.
- `remove`: the report is over.

Every report other than `remove` is live, and each live report is followed by
exactly one `remove`: from the application, from the silence timer that clears
a bar the application never removed (``TerminalView/progressReportTimeout``),
from the process exiting (``LocalProcessTerminalView``), or from the view
closing (``TerminalView/updateUiClosed()``); the last three arrive as a
synthetic report. A `remove` the application sends with no report live is not
passed on, since some shell integrations send one at every prompt, and nothing
is reported once the view closes.

The silence timer ends `error` and `pause` reports too, so with the default
timeout a failure the application leaves up becomes a `remove` after 15
seconds. A host that wants a failure to stay until the application clears it
sets ``TerminalView/progressReportTimeout`` to `nil`.

A host that runs its own session over a plain ``TerminalView`` (an SSH
connection, or its own ``LocalProcess``) calls
``TerminalView/endProgressReport()`` when the session ends, since a program
that goes away mid-report never sends its removal.

```swift
func progressReport (source: TerminalView, report: Terminal.ProgressReport) {
    switch report.state {
    case .set, .indeterminate: status = .working
    case .error: status = .failed
    case .pause: status = .paused
    case .remove: status = .idle
    }
}
```

The view keeps the live report in ``TerminalView/currentProgressReport``, so a
delegate attached while one is live, or a host that changes delegates, reads
the state there instead of waiting for the next report.

``TerminalViewDelegate/notification(source:title:body:)`` is called when the
application posts a desktop notification with OSC 777
(`ESC ] 777 ; notify ; title ; body BEL`) or with iTerm2's OSC 9
(`ESC ] 9 ; body BEL`), which arrives with an empty title. An OSC 9 payload that
is a number, alone or before a semicolon, is one of ConEmu's commands and is not
passed on. SwiftTerm never posts a notification itself:
whether it becomes a banner, a badge, or nothing at all is the host's policy.
The title and body are untrusted plain text, passed on verbatim, one call for
each sequence: any program that writes to the terminal can send them, including
a remote one over SSH or a file printed with `cat`. Do not present them as if
they came from the system, and expect them in bursts.

Both are defaulted to do nothing, so neither is a breaking change for an
existing delegate.

``LocalProcessTerminalView`` is its own ``TerminalViewDelegate``, so a host
that uses it implements
``LocalProcessTerminalViewDelegate/progressReported(source:report:)`` and
``LocalProcessTerminalViewDelegate/notificationPosted(source:title:body:)``
instead; the view forwards them, and they are defaulted there too. Their names
differ from the ``TerminalViewDelegate`` methods, so a type that conforms to
both protocols still compiles.

## Drawing the Progress Bar Yourself

When a program reports progress with OSC 9;4, ``TerminalView`` draws a thin bar
across the terminal's first line, which is the only place it can go. A host that
wants progress in its own chrome — a toolbar, a status footer, a tab — turns the
built-in bar off and draws from the reports it already receives:

```swift
terminalView.showsProgressBar = false
```

Draw from ``TerminalViewDelegate/progressReport(source:report:)``, or from
``LocalProcessTerminalViewDelegate/progressReported(source:report:)`` where the
host uses ``LocalProcessTerminalView``. Those carry what the application sent
and the removals the view makes on its own; a bar drawn from raw OSC input
never hears the silence timer expire a report, or the view close on one, and
stays busy with nothing behind it.

The reports keep arriving either way; only the drawing stops. While it is off no
report brings the bar back, and setting it to `true` again restores it — with the
report still running, if there is one. ``TerminalView/currentProgressReport``
holds the report that is live, for a host that starts drawing mid-report.
