#if !SWIFTTERM_EMBEDDED && (os(macOS) || os(iOS) || os(visionOS))
extension TerminalView {
    public func scroll (toPosition: Double)
    {
        let scroll = withTerminal { terminal -> (position: Int, changed: Bool) in
            let displayBuffer = terminal.displayBuffer
            let oldPosition = displayBuffer.yDisp
            let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
            let position = max(0, min(Int(Double(maxScrollback) * toPosition), maxScrollback))
            return (position, position != oldPosition)
        }
        if scroll.changed {
            scrollTo(row: scroll.position)
        } else {
            withTerminal { terminal in
                updateUserScrollingStateLocked(for: scroll.position, in: terminal.displayBuffer)
            }
        }
    }

    private func updateUserScrollingStateLocked(for row: Int, in displayBuffer: Buffer) {
        terminal.terminalLock.preconditionLocked()
        let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
        let isUserScrolling = row < maxScrollback
        userScrolling = isUserScrolling
        terminal.userScrolling = isUserScrolling
    }

    public func scrollTo (row: Int, notifyAccessibility: Bool = true)
    {
        _ = scrollToResolvedRow(notifyAccessibility: notifyAccessibility) { _ in row }
    }

    func scrollToResolvedRow(notifyAccessibility: Bool = true, resolve: (Terminal) -> Int?) -> Bool {
        let didScroll = withTerminal { terminal -> Bool? in
            guard let row = resolve(terminal) else { return nil }
#if os(iOS) || os(visionOS)
            resetManualScrollOffsetWithinRow()
#endif
            let displayBuffer = terminal.displayBuffer
            let maxScrollback = max(0, displayBuffer.lines.count - displayBuffer.rows)
            let targetRow = max(0, min(row, maxScrollback))
            updateUserScrollingStateLocked(for: targetRow, in: displayBuffer)
            if targetRow == displayBuffer.yDisp {
                return false
            }
            terminal.setViewYDisp (targetRow)

            // tell the terminal we want to refresh all the rows
            terminal.refresh (startRow: 0, endRow: terminal.rows)
            return true
        }
        guard let didScroll else { return false }
        finishRowScroll(didScroll: didScroll, notifyAccessibility: notifyAccessibility)
        return true
    }

    private func finishRowScroll(didScroll: Bool, notifyAccessibility: Bool) {
        guard didScroll else {
#if os(iOS) || os(visionOS)
            // Refresh the visual offset even if only the fraction of a row changed.
            updateScroller()
#endif
            return
        }
        renderOwner.mailbox.setAccessibilityNotification(notifyAccessibility)
        frameDriver.markDirty()
        terminalDelegate?.scrolled(source: self, position: scrollPosition)
        updateScroller()
#if os(macOS)
        showOverlayScroller()
#endif
    }
}
#endif
