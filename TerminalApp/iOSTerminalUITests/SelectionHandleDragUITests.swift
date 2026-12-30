import XCTest

final class SelectionHandleDragUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private struct HarnessState {
        let origin: CGPoint
        let cell: CGSize
        let cols: Int
        let offsetY: CGFloat
        let selection: String

        static func parse(_ label: String) -> HarnessState? {
            let parts = label.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.first == "ready" else { return nil }
            var values: [String: String] = [:]
            for part in parts.dropFirst() {
                guard let eq = part.firstIndex(of: "=") else { continue }
                let key = String(part[..<eq])
                let val = String(part[part.index(after: eq)...])
                values[key] = val
            }
            guard let originParts = values["origin"]?.split(separator: ","), originParts.count == 2,
                  let ox = Double(originParts[0]), let oy = Double(originParts[1]),
                  let cellParts = values["cell"]?.split(separator: ","), cellParts.count == 2,
                  let cw = Double(cellParts[0]), let ch = Double(cellParts[1]),
                  let cols = values["cols"].flatMap(Int.init),
                  let offsetY = values["offsetY"].flatMap(Double.init),
                  let selection = values["selection"] else {
                return nil
            }
            return HarnessState(
                origin: CGPoint(x: ox, y: oy),
                cell: CGSize(width: cw, height: ch),
                cols: cols,
                offsetY: CGFloat(offsetY),
                selection: selection
            )
        }
    }

    private func waitForState(
        in label: XCUIElement,
        timeout: TimeInterval = 5,
        matching predicate: @escaping (HarnessState) -> Bool
    ) -> HarnessState? {
        var matched: HarnessState?
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                if let parsed = HarnessState.parse(label.label), predicate(parsed) {
                    matched = parsed
                    return true
                }
                return false
            },
            object: nil
        )
        _ = XCTWaiter.wait(for: [expectation], timeout: timeout)
        return matched ?? HarnessState.parse(label.label)
    }

    private func point(_ app: XCUIApplication, x: CGFloat, y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    func testSelectionHandleDragTracksFingerWithoutLagAndMissedDragScrolls() {
        let app = XCUIApplication()
        app.launchArguments = ["--pointer-input-test", "--handle-drag-test"]
        app.launch()

        let stateLabel = app.staticTexts["handleDragState"]
        XCTAssertTrue(stateLabel.waitForExistence(timeout: 5))
        guard let initial = waitForState(in: stateLabel, timeout: 6, matching: { $0.cols >= 5 }) else {
            XCTFail("Harness never became ready: \(stateLabel.label)")
            return
        }

        let row: CGFloat = 2
        // Double-tap "hello" at the right edge of row 2.
        let wordX = initial.origin.x + (CGFloat(initial.cols) - 2.5) * initial.cell.width
        let wordY = initial.origin.y + (row + 0.5) * initial.cell.height
        point(app, x: wordX, y: wordY).doubleTap()

        let afterDoubleTap = waitForState(in: stateLabel, timeout: 4, matching: { $0.selection == "hello" })
        XCTAssertEqual(afterDoubleTap?.selection, "hello", stateLabel.label)

        // End knob sits at the right edge of row 2, 6pt below the row.
        let endKnobX = initial.origin.x + CGFloat(initial.cols) * initial.cell.width
        let endKnobY = initial.origin.y + (row + 1) * initial.cell.height + 6

        // Drag end handle 25pt to the right: keeps "hello".
        point(app, x: endKnobX, y: endKnobY).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: endKnobX + 25, y: endKnobY)
        )
        let afterRightDrag = waitForState(in: stateLabel, timeout: 2, matching: { $0.selection == "hello" })
        XCTAssertEqual(afterRightDrag?.selection, "hello", stateLabel.label)

        // Drag end handle 2 cells to the left: must select "hel" (not "hell").
        point(app, x: endKnobX, y: endKnobY).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: endKnobX - 2 * initial.cell.width, y: endKnobY)
        )
        let afterLeftDrag = waitForState(in: stateLabel, timeout: 4, matching: { $0.selection == "hel" })
        XCTAssertEqual(afterLeftDrag?.selection, "hel", stateLabel.label)

        // After lifting at "hel", drag the end handle 2 cells back right:
        // must reach col == cols and restore "hello".
        let movedEndKnobX = initial.origin.x + CGFloat(initial.cols - 2) * initial.cell.width
        point(app, x: movedEndKnobX, y: endKnobY).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: endKnobX, y: endKnobY)
        )
        let afterRestoreDrag = waitForState(in: stateLabel, timeout: 4, matching: { $0.selection == "hello" })
        XCTAssertEqual(afterRestoreDrag?.selection, "hello", stateLabel.label)

        // Drag the end handle straight down 2 rows: must extend vertically across
        // rows without clearing or letting the scroll view steal the drag.
        point(app, x: endKnobX, y: endKnobY).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: endKnobX, y: endKnobY + 2 * initial.cell.height)
        )
        let afterVerticalDrag = waitForState(
            in: stateLabel,
            timeout: 4,
            matching: { $0.selection.contains("row 3") }
        )
        XCTAssertTrue(
            afterVerticalDrag?.selection.contains("row 3") == true,
            "Vertical handle drag should extend onto row 3: \(stateLabel.label)"
        )
        let selectionBeforeMiss = afterVerticalDrag?.selection ?? ""

        // Drag away from both handles (vertically in the upper half of the terminal):
        // selection must remain unchanged and the scroll view must be allowed to scroll.
        let offsetBeforeMiss = afterVerticalDrag?.offsetY ?? 0
        let awayX = initial.origin.x + 40
        let awayStartY = initial.origin.y + 10 * initial.cell.height
        let awayEndY = initial.origin.y + 4 * initial.cell.height
        point(app, x: awayX, y: awayStartY).press(
            forDuration: 0.05,
            thenDragTo: point(app, x: awayX, y: awayEndY)
        )
        let afterMissedDrag = waitForState(
            in: stateLabel,
            timeout: 3,
            matching: { $0.offsetY > offsetBeforeMiss + 10 }
        )
        XCTAssertEqual(afterMissedDrag?.selection, selectionBeforeMiss, stateLabel.label)
        XCTAssertGreaterThan(
            afterMissedDrag?.offsetY ?? 0,
            offsetBeforeMiss + 10,
            "A missed drag should let the scroll view scroll: \(stateLabel.label)"
        )
    }
}
