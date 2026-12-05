import XCTest

final class TapSelectionTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testDoubleTapSelectsWordAtFirstTapWhenKeyboardShrinksTerminal() {
        checkSelection(taps: 2, text: "target")
    }

    func testTripleTapSelectsLineAtFirstTapWhenKeyboardShrinksTerminal() {
        checkSelection(taps: 3, text: "target first tap")
    }

    private func checkSelection(taps: Int, text: String) {
        let app = XCUIApplication()
        app.launchArguments = ["--pointer-input-test", "--tap-selection-test"]
        app.launch()
        let target = app.staticTexts["tapSelectionTarget"]
        let result = app.staticTexts["tapSelectionResult"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            result.label == "Full: none" && !app.keyboards.firstMatch.exists && target.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, result.label)
        target.tap(withNumberOfTaps: taps, numberOfTouches: 1)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@ AND label != %@", "Shrunk: ", "Shrunk: none"), object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 4), .completed, result.label)
        XCTAssertEqual(result.label, "Shrunk: \(text)")
    }
}
