# Adopting the render loop

What changes for an application moving to the branch where SwiftTerm prepares
and draws frames off the main thread.

## Overview

On macOS and iOS, a terminal using the GPU renderer now prepares and submits
its frames on a dedicated render thread, driven by the display link. The main
thread captures view state, signals the loop, and applies the AppKit or UIKit
side effects the loop hands back. On macOS, main-thread stall p99 under a
flood drops from roughly 7–19 ms to 0.03–0.12 ms. On an iPhone, under a
full-screen TUI redraw every 33 ms, the main thread goes from 25% busy to
about 1%, and its busy-stretch p99 from about 10 ms to 0.2 ms.

Most applications need few changes. View code must use the copied state and
command APIs instead of retaining the view's internal ``Terminal``. The list
below gives the changes in the order that they are likely to matter.

## 1. `setNeedsDisplay` does not force a terminal repaint

If your code calls `setNeedsDisplay` on the terminal view to refresh it after
changing terminal state, **that call does nothing.** `TerminalView.draw(_:)` returns
immediately whenever a GPU renderer is attached, and frames come from the frame
driver instead.

This was already true whenever Metal was enabled. It matters more now because
Metal is the default on macOS.

```swift
terminal.softReset()
```

The view reset, palette, and feed APIs mark the frame themselves.
``TerminalView/requestRedraw()`` remains safe from any thread for custom drawing
state that SwiftTerm cannot observe.

## 2. Metal is on by default, on a new surface

``TerminalView/setUseMetal(_:)`` is unchanged. What changed is what you get:
a `CAMetalLayer` this view owns, drawn from the render loop, rather than an
`MTKView` drawn from AppKit's or UIKit's display cycle.

- ``TerminalView/usesMetalLayerSurface`` and
  ``TerminalView/setUsesMetalLayerSurface(_:)`` select the surface at runtime.
  Setting it while Metal is running rebuilds the surface in place.
- ``TerminalView/isUsingRenderLoop`` reports whether frames are actually being
  prepared off the main thread.
- `SWIFTTERM_METAL_LAYER=0` in the environment starts on the old `MTKView`
  surface. That is the rollback if you hit something; please report it.

## 3. You can call `send` and `feed` from any thread

``TerminalView/send(data:)`` used to assert it was on the main thread. It no
longer does: it takes the terminal lock around the state it mutates. An SSH or
agent transport can call it directly.

If you marshal input to the main thread only to satisfy that old contract, you
can stop.

The one rule: do not call it from inside a terminal delegate callback. Those
run with the lock held, and a precondition catches the mistake rather than
deadlocking.

## 4. `sizeChanged` may arrive a frame later than the resize

During a live window drag, SwiftTerm coalesces resizes to one per display
frame. Your ``TerminalViewDelegate/sizeChanged(source:newCols:newRows:)`` is
therefore called after the drag step that caused it, not inside it.

That breaks the re-entrancy guard applications write when they resize a window
from this callback:

```swift
// Fragile: `changingSize` is already false when the callback arrives.
if changingSize { return }
changingSize = true
window.setFrame(optimal, display: true, animate: true)
changingSize = false
```

Compare frames instead of using a flag, and do not animate the resize —
animating it is a measurable performance problem in its own right. <doc:Embedding>
has the numbers and a correct implementation.

Applications that do not resize a window from `sizeChanged` — anything with a
fixed layout, or SwiftUI-driven sizing — are unaffected.

On iOS a resize (a rotation, the keyboard) is drawn during layout and presented
with the Core Animation transaction, so the rotation never shows the new grid
stretched to the old bounds. `sizeChanged` is still called synchronously from
`layoutSubviews`; the frame's other side effects, such as the scroller and
accessibility updates, follow on a later main-thread turn.

## 5. Delegate callbacks and your own threads

Unchanged, but easier to get wrong now that more of SwiftTerm is concurrent:
terminal delegate methods can fire on the parse thread with the terminal lock
held. Capture what you need and hop to the main queue yourself. Do not call
back into SwiftTerm APIs that take the lock.

## 6. What you get for free

No action needed for any of these:

- Frames continue while the main thread is busy.
- Input-to-glyph latency roughly halved; the old 150 ms post-input special case
  is gone.
- The terminal stops drawing entirely when occluded, miniaturised, or the
  application is hidden, and on iOS while the application is in the
  background or the view is out of a window. On iOS the background
  notification pauses the render loop and waits for the GPU before it returns,
  since iOS terminates an application that submits GPU work in the background.
- The synchronized-output safety valve fires even while the main thread is
  blocked, so an application that sets DECSET 2026 and never clears it can no
  longer wedge the display.

## Topics

### Related

- <doc:Embedding>
- <doc:GPURendering>
- ``TerminalView/requestRedraw()``
- ``TerminalView/setUsesMetalLayerSurface(_:)``
