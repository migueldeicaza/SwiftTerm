//
//  ShellTemporaryDirectory.swift
//  MacTerminal
//

import Foundation

/// A private temporary directory for one shell.
///
/// Kitty graphics clients put images in `TMPDIR`, and the terminal reads and
/// then removes them. Give the same directory to the shell and to
/// `KittyGraphicsConfiguration.trustedTemporaryDirectory`, so that the
/// terminal does not have to trust the temporary directory of the user.
///
/// The host creates this directory, so the host must remove it:
/// - Call `remove()` when the terminal closes. This includes a shell exit.
/// - Call `removeAll()` when the application quits.
/// - Call `removeStale()` at launch. No code runs after a crash or a forced
///   quit, so the next launch must remove what is left.
///
/// Other programs also put files in `TMPDIR`, and the user can need them after
/// the terminal closes. The host did not create these files, so it must not
/// delete them. Removal uses `rmdir`, which removes only an empty directory.
@MainActor
final class ShellTemporaryDirectory {
    let url: URL

    private static var active: [URL: ShellTemporaryDirectory] = [:]
    nonisolated private static let prefix = "MacTerminal-"

    /// Returns nil if the system cannot create the directory. In that case,
    /// do not enable temporary file transfers, and do not set `TMPDIR`.
    init?() {
        // The process ID lets a later launch find directories with no owner.
        // mkdtemp selects an unused name and sets the mode to 0700.
        let template = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.prefix)\(getpid()).XXXXXX")
        var path = Array(template.path.utf8CString)
        guard mkdtemp(&path) != nil else { return nil }
        url = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        Self.active[url] = self
        // Info.plist permits sudden termination: macOS can then kill the app
        // on quit and not call applicationWillTerminate. Prevent this while
        // there is a directory to remove.
        ProcessInfo.processInfo.disableSuddenTermination()
    }

    /// Removes the directory if it is empty. More calls have no effect.
    func remove() {
        guard Self.active[url] != nil else { return }
        // The shell can remove its own directory, so ENOENT is not a failure.
        // After other failures keep the entry: removeAll() tries again, and
        // the directory can be empty then.
        guard rmdir(url.path) == 0 || errno == ENOENT else { return }
        Self.active[url] = nil
        ProcessInfo.processInfo.enableSuddenTermination()
    }

    static func removeAll() {
        for directory in Array(active.values) {
            directory.remove()
        }
    }

    /// Removes the empty directories of MacTerminal processes that no longer
    /// exist. The temporary directory of the user can have many entries, so do
    /// not call this on the main thread.
    nonisolated static func removeStale() {
        let root = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            guard let pid = ownerProcess(of: name) else { continue }
            // Only ESRCH shows that the process does not exist. If the system
            // used the ID again, a later launch removes the directory.
            guard kill(pid, 0) == -1, errno == ESRCH else { continue }
            _ = rmdir(root.appendingPathComponent(name).path)
        }
    }

    /// Gets the process ID from a name that `init` made, and nil for others.
    nonisolated private static func ownerProcess(of name: String) -> pid_t? {
        guard name.hasPrefix(prefix) else { return nil }
        let parts = name.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 6,
              let pid = pid_t(parts[0]), pid > 0 else { return nil }
        return pid
    }
}
