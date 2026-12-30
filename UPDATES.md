# SwiftTerm updates

This file records the changes that can affect applications that use
SwiftTerm. Each entry gives the date, what changed, and what you must or can
do. Read the entries that are newer than the version that you use now.

The newest entry is first.

## 2026-12-30: Exact size for external images

### What changed

- **New: `TerminalExternalImage.init(image:column:size:)` and `size`.** An
  inline image slice in a `TerminalExternalFrame` can now have a size with a
  fraction, for example 20.5 points for 41 device pixels on a display with two
  pixels per point. Before, the size was in whole points, and the renderers
  scaled such a slice.

### What you must do

Nothing. `init(image:column:width:height:)`, `width` and `height` still work.

### What you can do

If you calculate the size of a slice from device pixels, give the exact size
and do not round it:

```swift
let size = CGSize(width: CGFloat(pixelWidth) / displayScale,
                  height: CGFloat(pixelHeight) / displayScale)
let slice = TerminalExternalImage(image: image, column: column, size: size)
```

## 2026-12-07: Host resolution of local links (macOS)

Pull request: [#856](https://github.com/migueldeicaza/SwiftTerm/pull/856)

### What changed

- **New: `resolveLocalLink(_:shellDirectory:)`.** A `TerminalView` subclass
  can override this method to tell SwiftTerm which file a path in the
  terminal output refers to. Use it when your application knows where the
  session's files are, for example a project directory or a container that
  is mounted in a local folder.
- **The pointer, the preview and the click use the same answer.** The
  pointing hand, the Command-hover preview of OSC 8 links, the default opener
  and `TerminalLinkRequest.isAllowedByDefaultPolicy(_:)` all use the result of
  `resolveLocalLink`.
- **The Command-hover preview shows the result of the link policy.** The
  preview shows the file that a click opens. When
  `pointerShowsHand(overLink:isExplicit:)` returns false, the preview adds
  "(blocked)". Before, the preview showed the target text and did not check
  it.
- **`file://` links that name this Mac can open.** `ls --hyperlink` and
  `eza --hyperlink` write links such as `file://my-mac.local/Users/me/a.txt`.
  SwiftTerm blocked these links before. Now it accepts the hostname of this
  Mac, with the same check that it uses for OSC 7. The file safety checks
  still apply.
- **A full reset clears the directory (all platforms).** When a full reset
  (RIS, for example from the `reset` command) clears a directory that the
  shell reported with OSC 7, SwiftTerm now calls the directory callbacks:
  - `TerminalDelegate.hostCurrentDirectoryUpdated(source:)`. Then
    `source.hostCurrentDirectory` is nil.
  - `TerminalViewDelegate.hostCurrentDirectoryUpdate(source:directory:)`, and
    the same method of `LocalProcessTerminalViewDelegate`, with `directory`
    set to nil.

### Do you need to change your code?

Your code compiles without changes. Check these items:

1. **Do you show or keep the shell's directory?** For example in a window
   title, a proxy icon, or a "new tab in the same directory" command. Make
   sure that a nil directory does not clear or break this state. Shells that
   send OSC 7 at each prompt send the directory again after the reset.
2. **Does your `requestOpenLink(source:request:)` open links that the default
   policy blocks?** For example, files on a remote host. Then the preview now
   shows these links as "(blocked)". Override
   `pointerShowsHand(overLink:isExplicit:)` and return true for these links.
   This one override corrects the pointer and the preview:

   ```swift
   final class RemoteTerminalView: TerminalView {
       override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
           if opensRemotely(link) {
               return true
           }
           return super.pointerShowsHand(overLink: link, isExplicit: isExplicit)
       }
   }
   ```

If you do not do these things, you do not need to change your code.

### How to use the new feature

Override `resolveLocalLink(_:shellDirectory:)` in a subclass of
`TerminalView` or `LocalProcessTerminalView`. The method receives:

- `link`: the text as the terminal output has it, for example
  `main.swift:12`, `Makefile:3` or `~/notes.txt`.
- `shellDirectory`: the local directory that the shell reported with OSC 7,
  or nil. SwiftTerm gives it even when `resolvesLinksAgainstShellDirectory` is
  false. OSC 7 is terminal output, so it does not prove that the session is
  local.

Return one of these values:

| Value | Result |
|---|---|
| `.file(url)` | Open this file URL, after the SwiftTerm file checks. Remove a `:line` or `:line:column` suffix first. A URL that is not a file URL blocks the link. |
| `.blocked` | Do not open the link. A click shows an alert that says that the application does not open the target. |
| `.useDefault` | Use the default policy, as before. Return it for the paths that your application does not know. This is the default. |

This example opens relative paths from a project directory:

```swift
final class ProjectTerminalView: LocalProcessTerminalView {
    var projectRoot: URL? {
        didSet { invalidateLocalLinkResolution() }
    }

    override func resolveLocalLink(_ link: String, shellDirectory: URL?) -> TerminalLocalLinkResolution {
        guard let projectRoot, !link.hasPrefix("/"), !link.hasPrefix("~") else {
            return .useDefault
        }
        // Remove a ":line" or ":line:column" suffix.
        let path = link.replacingOccurrences(
            of: #":[0-9]+(:[0-9]+)?$"#, with: "", options: .regularExpression)
        let url = projectRoot.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: url.path) ? .file(url) : .useDefault
    }
}
```

This example maps a container path to the local folder that the container
mounts:

```swift
override func resolveLocalLink(_ link: String, shellDirectory: URL?) -> TerminalLocalLinkResolution {
    let containerRoot = "/workspace/"
    guard link.hasPrefix(containerRoot) else { return .useDefault }
    let relative = String(link.dropFirst(containerRoot.count))
    return .file(localWorkspace.appendingPathComponent(relative))
}
```

Obey these rules:

- **Keep the method fast.** SwiftTerm calls it on the main thread when the
  pointer moves onto a link, for the preview, and on a click. Do not do
  network or other slow work in it.
- **Do not call `withTerminal` or `getTerminal()` in it.** The method can run
  while the terminal lock is held.
- **Call `invalidateLocalLinkResolution()` when your answers change**, for
  example when the user opens a different project. The pointer and the
  preview keep an answer while they stay on a link, until the shell directory
  changes or you call this method. A click always resolves the link again.
- **SwiftTerm does not call the method** for URLs such as `https://…` or
  `tel:…`, for text with unsafe characters, or when OSC 7 names a different
  host.

To open a file at a line or column, also implement
`requestOpenLink(source:request:)`. Resolve `request.link` with the same code,
and give the line to your editor. A file URL has no line or column.
