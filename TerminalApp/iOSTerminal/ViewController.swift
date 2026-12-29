//
//  ViewController.swift
//  SwiftTerm
//
//  Created by Miguel de Icaza on 3/19/19.
//  Copyright © 2019 Miguel de Icaza. All rights reserved.
//

import UIKit
import SwiftUI
import SwiftTerm

class ViewController: UIViewController {
    private var hostingController: UIHostingController<SSHLoginView>?
#if DEBUG
    private var didOpenPointerTestAtLaunch = false
#endif

    override func viewDidLoad() {
        super.viewDidLoad()

        let rootView = SSHLoginView()
        let hosting = UIHostingController(rootView: rootView)
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        hosting.didMove(toParent: self)
        hostingController = hosting
#if DEBUG
        let handleButton = UIButton(type: .system)
        handleButton.setTitle("Handle Test", for: .normal)
        handleButton.accessibilityIdentifier = "handleValidationButton"
        handleButton.addTarget(self, action: #selector(showHandleValidation), for: .touchUpInside)

        let pointerButton = UIButton(type: .system)
        pointerButton.setTitle("Pointer Test", for: .normal)
        pointerButton.accessibilityIdentifier = "pointerTestButton"
        pointerButton.addTarget(self, action: #selector(showPointerTest), for: .touchUpInside)

        let debugButtons = UIStackView(arrangedSubviews: [handleButton, pointerButton])
        debugButtons.spacing = 12
        debugButtons.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(debugButtons)
        NSLayoutConstraint.activate([
            debugButtons.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            debugButtons.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8)
        ])
#endif
    }

#if DEBUG
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didOpenPointerTestAtLaunch, presentedViewController == nil else { return }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--pointer-input-test") {
            didOpenPointerTestAtLaunch = true
            showPointerTest()
        } else if args.contains("--handle-validation") {
            didOpenPointerTestAtLaunch = true
            showHandleValidation()
        }
    }

    @objc private func showPointerTest() {
        let controller = PointerTestViewController()
        controller.modalPresentationStyle = .fullScreen
        present(controller, animated: false)
    }

    @objc private func showHandleValidation() {
        let controller = HandleValidationViewController()
        controller.modalPresentationStyle = .fullScreen
        present(controller, animated: false)
    }
#endif
}

#if DEBUG
/// Observes real pointer input without an SSH connection.
private final class PointerTestViewController: UIViewController, TerminalViewDelegate {
    private let terminalView = SwiftTerm.TerminalView(frame: .zero)
    private let modeControl = UISegmentedControl(items: ["Off", "1000", "1002", "1003"])
    private let reportingSwitch = UISwitch()
    private let reportLabel = UILabel()
    private let countLabel = UILabel()
    private let scrollLabel = UILabel()
    private var motionCount = 0
    private var wheelCount = 0
    private var reportCount = 0
    private var pendingReport = ""
    private var didPopulate = false
    private let testsTapSelection = ProcessInfo.processInfo.arguments.contains("--tap-selection-test")
    private let testsHandleDrag = ProcessInfo.processInfo.arguments.contains("--handle-drag-test")
    private let tapTarget = UILabel()
    private let keyboardPrewarmField = UITextField()
    private var tapSelectionBottomInset: CGFloat = 0
    private var terminalBottom: NSLayoutConstraint!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Pointer Input Test"
        title.font = .preferredFont(forTextStyle: .headline)
        let close = UIButton(type: .system)
        close.setTitle("Close", for: .normal)
        close.addTarget(self, action: #selector(closeTest), for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, close])
        header.distribution = .equalSpacing
        modeControl.selectedSegmentIndex = 3
        modeControl.accessibilityLabel = "Mouse tracking mode"
        modeControl.accessibilityIdentifier = "pointerMode"
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        let gateLabel = UILabel()
        gateLabel.text = "Allow mouse reporting"
        reportingSwitch.isOn = true
        reportingSwitch.accessibilityLabel = "Allow mouse reporting"
        reportingSwitch.accessibilityIdentifier = "pointerReportingGate"
        reportingSwitch.addTarget(self, action: #selector(gateChanged), for: .valueChanged)
        let gate = UIStackView(arrangedSubviews: [gateLabel, reportingSwitch])
        gate.distribution = .equalSpacing
        reportLabel.text = "Last report: none"
        reportLabel.numberOfLines = 2
        reportLabel.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        reportLabel.accessibilityIdentifier = "pointerLastReport"
        countLabel.accessibilityIdentifier = "pointerCounters"
        scrollLabel.accessibilityIdentifier = "pointerScrollPosition"
        scrollLabel.text = "Local scroll: bottom"
        updateCounts()
        let controls = UIStackView(arrangedSubviews: [header, modeControl, gate, reportLabel, countLabel, scrollLabel])
        controls.axis = .vertical
        controls.spacing = 8
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controls)
        terminalView.terminalDelegate = self
        terminalView.accessibilityLabel = "Pointer test terminal"
        terminalView.accessibilityIdentifier = "pointerTerminal"
        terminalView.contentInsetAdjustmentBehavior = .never
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(terminalView)
        terminalBottom = terminalView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        if testsTapSelection {
            // The accessibility target stays at the same screen position when the host shrinks.
            tapTarget.text = "Tap selection target"
            tapTarget.textColor = .clear
            tapTarget.isUserInteractionEnabled = true
            tapTarget.accessibilityIdentifier = "tapSelectionTarget"
            terminalView.isAccessibilityElement = false
            terminalView.addSubview(tapTarget)
            countLabel.accessibilityIdentifier = "tapSelectionResult"
            keyboardPrewarmField.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            keyboardPrewarmField.accessibilityElementsHidden = true
            view.addSubview(keyboardPrewarmField)
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(shrinkForKeyboard),
                               name: UIResponder.keyboardWillShowNotification, object: nil)
            center.addObserver(self, selector: #selector(dismissPrewarmedKeyboard(_:)),
                               name: UIResponder.keyboardDidShowNotification, object: nil)
            center.addObserver(self, selector: #selector(armTapSelectionTest),
                               name: UIResponder.keyboardDidHideNotification, object: nil)
        }
        if testsHandleDrag {
            countLabel.accessibilityIdentifier = "handleDragState"
            countLabel.text = "waiting"
            terminalView.feed(text: "\u{1b}[?25l")
        }
        let trailingConstant: CGFloat = testsHandleDrag ? -60 : 0
        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            controls.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            controls.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            terminalView.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 12),
            terminalView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: trailingConstant),
            terminalBottom
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !testsTapSelection, !testsHandleDrag, !didPopulate, terminalView.bounds.height > 0 else { return }
        didPopulate = true
        terminalView.feed(text: (1...80).map { "Line \($0): move the pointer or scroll the wheel.\r\n" }.joined())
        terminalView.scrollTo(row: Int.max)
        modeChanged()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if testsTapSelection && !didPopulate { keyboardPrewarmField.becomeFirstResponder() }
        if testsHandleDrag && !didPopulate {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.populateHandleDragTest()
            }
        }
    }

    private func populateHandleDragTest() {
        guard !didPopulate else { return }
        didPopulate = true
        modeControl.selectedSegmentIndex = 0
        modeChanged()
        let dimensions = terminalView.terminalDimensions
        guard dimensions.cols >= 5, dimensions.rows >= 6 else { return }
        let rightEdgeHello = String(repeating: " ", count: dimensions.cols - 5) + "hello"
        var lines: [String] = [
            "row 0 filler",
            "row 1 filler",
            rightEdgeHello
        ]
        for row in 3..<80 {
            lines.append("row \(row) scrollback line")
        }
        // Hide cursor so XCUITest does not wait on a blinking caret animation.
        terminalView.feed(text: "\u{1b}[?25l\u{1b}[2J\u{1b}[H" + lines.joined(separator: "\r\n"))
        terminalView.scrollTo(row: 0)
        updateHandleDragState()
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            if let self {
                MainActor.assumeIsolated { self.updateHandleDragState() }
            } else {
                timer.invalidate()
            }
        }
    }

    private func updateHandleDragState() {
        let dimensions = terminalView.terminalDimensions
        guard dimensions.cols > 0, dimensions.rows > 0 else { return }
        let grid = terminalView.getOptimalFrameSize()
        let cellW = grid.width / CGFloat(dimensions.cols)
        let cellH = grid.height / CGFloat(dimensions.rows)
        let origin = terminalView.convert(terminalView.bounds.origin, to: nil)
        let selection = (terminalView.getSelection() ?? "none")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let state = String(
            format: "ready|origin=%.2f,%.2f|cell=%.4f,%.4f|cols=%d|offsetY=%.1f|selection=%@",
            origin.x, origin.y, cellW, cellH, dimensions.cols, terminalView.contentOffset.y, selection
        )
        if countLabel.text != state {
            countLabel.text = state
        }
    }

    @objc private func dismissPrewarmedKeyboard(_ notification: Notification) {
        guard keyboardPrewarmField.isFirstResponder,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let screen = view.window?.screen else { return }
        // Leave room for the system keyboard so the second and third taps still hit the terminal.
        let keyboardTop = view.convert(frame, from: screen.coordinateSpace).minY
        let bottom = view.safeAreaLayoutGuide.layoutFrame.maxY
        tapSelectionBottomInset = max(0, bottom - keyboardTop)
        keyboardPrewarmField.resignFirstResponder()
    }

    @objc private func armTapSelectionTest() {
        guard !keyboardPrewarmField.isFirstResponder, !didPopulate else { return }
        didPopulate = true
        terminalBottom.constant = -tapSelectionBottomInset
        view.layoutIfNeeded()
        populateTapSelectionTest()
    }

    private func populateTapSelectionTest() {
        modeControl.selectedSegmentIndex = 0
        modeChanged()
        let dimensions = terminalView.terminalDimensions
        guard dimensions.rows >= 6, dimensions.cols > 0 else { return }
        let grid = terminalView.getOptimalFrameSize()
        let cell = CGSize(width: grid.width / CGFloat(dimensions.cols),
                          height: grid.height / CGFloat(dimensions.rows))
        let row = dimensions.rows - 6
        // Fill scrollback so reducing the viewport also trims the oldest buffer rows.
        // The tap location stays inside the view after shrinking by four rows.
        let scrollbackRows = 8
        terminalView.changeScrollback(scrollbackRows)
        let lines = (0..<(scrollbackRows + dimensions.rows)).map {
            $0 == scrollbackRows + row ? "target first tap" : "other\($0) different row"
        }
        terminalView.feed(text: lines.joined(separator: "\r\n"))
        terminalView.scrollTo(row: Int.max)
        tapTarget.frame = CGRect(x: cell.width * 2,
                                 y: CGFloat(scrollbackRows + row) * cell.height,
                                 width: cell.width * 3, height: cell.height)
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            if let self {
                MainActor.assumeIsolated { self.readSelection() }
            } else {
                timer.invalidate()
            }
        }
    }

    @objc private func shrinkForKeyboard() {
        guard didPopulate, terminalView.isFirstResponder else { return }
        let rowHeight = terminalView.getOptimalFrameSize().height / CGFloat(terminalView.terminalDimensions.rows)
        let targetInHost = terminalView.convert(tapTarget.frame, to: view)
        terminalBottom.constant = -tapSelectionBottomInset - rowHeight * 4
        view.layoutIfNeeded()
        terminalView.scrollTo(row: Int.max)
        tapTarget.frame = terminalView.convert(targetInHost, from: view)
    }

    private func readSelection() {
        let selection = terminalView.getSelection() ?? "none"
        let result = "\(terminalBottom.constant < -tapSelectionBottomInset ? "Shrunk" : "Full"): \(selection.trimmingCharacters(in: .whitespacesAndNewlines))"
        if countLabel.text != result { countLabel.text = result }
    }

    @objc private func closeTest() { dismiss(animated: true) }

    @objc private func modeChanged() {
        terminalView.feed(text: "\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006h")
        if modeControl.selectedSegmentIndex > 0 {
            let modes = [0, 1000, 1002, 1003]
            terminalView.feed(text: "\u{1b}[?\(modes[modeControl.selectedSegmentIndex])h")
        }
    }

    @objc private func gateChanged() {
        terminalView.allowMouseReporting = reportingSwitch.isOn
    }

    private func updateCounts() {
        countLabel.text = "Reports: \(reportCount)  Motion: \(motionCount)  Wheel: \(wheelCount)"
    }

    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {
        pendingReport += String(decoding: data, as: UTF8.self)
        while let start = pendingReport.range(of: "\u{1b}[<") {
            let body = pendingReport[start.upperBound...]
            guard let end = body.firstIndex(where: { $0 == "M" || $0 == "m" }) else { break }
            let fields = body[..<end].split(separator: ";").compactMap { Int($0) }
            let raw = String(pendingReport[start.lowerBound...end])
            pendingReport.removeSubrange(...end)
            guard fields.count == 3 else { continue }
            reportCount += 1
            if fields[0] & 64 != 0 { wheelCount += 1 }
            else if fields[0] & 32 != 0 { motionCount += 1 }
            reportLabel.text = "Last: \(raw.replacingOccurrences(of: "\u{1b}", with: "ESC"))\nCb=\(fields[0]) column=\(fields[1]) row=\(fields[2])"
            updateCounts()
        }
        if pendingReport.utf8.count > 4096 { pendingReport = "" }
    }

    func scrolled(source: SwiftTerm.TerminalView, position: Double) {
        scrollLabel.text = String(format: "Local scroll: %.3f", position)
    }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func requestOpenLink(source: SwiftTerm.TerminalView, request: TerminalLinkRequest) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}

/// Interactive on-device harness for validating iOS selection handle dragging,
/// right-edge pickup, short selections, scrolled-back dragging, missed-drag
/// scrolling, and edge autoscroll on real hardware.
private final class HandleValidationViewController: UIViewController, TerminalViewDelegate {
    private let terminalView = SwiftTerm.TerminalView(frame: .zero)
    private let selectionLabel = UILabel()
    private let metricsLabel = UILabel()
    private let narrowButton = UIButton(type: .system)
    private var terminalTrailing: NSLayoutConstraint!
    private var terminalBottom: NSLayoutConstraint!
    private var isNarrow = true
    private var lastPopulatedCols = 0
    private var didStartTimer = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let title = UILabel()
        title.text = "Handle Validation"
        title.font = .preferredFont(forTextStyle: .headline)
        let close = UIButton(type: .system)
        close.setTitle("Close", for: .normal)
        close.addTarget(self, action: #selector(closeScreen), for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, close])
        header.distribution = .equalSpacing

        selectionLabel.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        selectionLabel.numberOfLines = 1
        selectionLabel.lineBreakMode = .byTruncatingMiddle
        selectionLabel.textColor = .label
        selectionLabel.text = "Selected: (none)"

        metricsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        metricsLabel.numberOfLines = 1
        metricsLabel.textColor = .secondaryLabel
        metricsLabel.text = "OffsetY: 0.0  Grid: --"

        let topButton = makeActionButton("Top", action: #selector(scrollToTop))
        let midButton = makeActionButton("Mid", action: #selector(scrollToMid))
        let bottomButton = makeActionButton("Bot", action: #selector(scrollToBottom))
        narrowButton.setTitle("Narrow: ON", for: .normal)
        narrowButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        narrowButton.addTarget(self, action: #selector(toggleNarrow), for: .touchUpInside)
        let clearButton = makeActionButton("Clear", action: #selector(clearSelection))
        let kbButton = makeActionButton("Hide KB", action: #selector(dismissKeyboard))

        let actions = UIStackView(arrangedSubviews: [topButton, midButton, bottomButton, narrowButton, clearButton, kbButton])
        actions.distribution = .equalSpacing

        let hud = UIStackView(arrangedSubviews: [header, selectionLabel, metricsLabel, actions])
        hud.axis = .vertical
        hud.spacing = 6
        hud.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hud)

        terminalView.terminalDelegate = self
        terminalView.allowMouseReporting = false
        terminalView.contentInsetAdjustmentBehavior = .never
        terminalView.layer.borderWidth = 1.5
        terminalView.layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.55).cgColor
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(terminalView)

        terminalTrailing = terminalView.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor,
            constant: -60
        )
        terminalBottom = terminalView.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor,
            constant: -16
        )

        NSLayoutConstraint.activate([
            hud.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            hud.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            hud.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            terminalView.topAnchor.constraint(equalTo: hud.bottomAnchor, constant: 8),
            terminalView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            terminalTrailing,
            terminalBottom
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let cols = terminalView.terminalDimensions.cols
        guard cols >= 20, terminalView.bounds.height > 0 else { return }
        if cols != lastPopulatedCols {
            lastPopulatedCols = cols
            populateSample(cols: cols)
        }
        if !didStartTimer {
            didStartTimer = true
            Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
                if let self {
                    MainActor.assumeIsolated { self.updateStatus() }
                } else {
                    timer.invalidate()
                }
            }
        }
    }

    private func makeActionButton(_ title: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func rightEdgeLine(prefix: String, word: String, cols: Int) -> String {
        let pad = max(1, cols - prefix.count - word.count)
        return prefix + String(repeating: " ", count: pad) + word
    }

    private func populateSample(cols: Int) {
        var lines: [String] = [
            "[00] TOP EDGE -- drag above to autoscroll",
            "[01] alpha beta gamma delta epsilon",
            rightEdgeLine(prefix: "[02] EDGE:", word: "hello", cols: cols),
            "[03] SHORT: a ab cd ef xy z 12 34",
            "[04] The quick brown fox jumps over",
            "[05] the lazy dog near the river.",
            "[06] \u{5d0}\u{5d1}\u{5d2}\u{5d3}\u{5d4}\u{5d5}\u{5d6}\u{5d7}\u{5d8}\u{5d9} abc  (RTL pickup)",
            "[07] 0123456789 0123456789 0123456789"
        ]
        for row in 8..<80 {
            if row == 35 {
                lines.append(rightEdgeLine(prefix: "[35] MID: a ab cd", word: "world", cols: cols))
            } else if row == 79 {
                lines.append("[79] BOTTOM EDGE -- drag below to scroll")
            } else {
                lines.append(String(format: "[%02d] scrollback line %02d  one two three", row, row))
            }
        }
        // Reset terminal, disable mouse tracking, populate clean grid, start at top.
        terminalView.feed(text: "\u{1b}c\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l" + lines.joined(separator: "\r\n"))
        terminalView.scrollTo(row: 0)
        updateStatus()
    }

    private func updateStatus() {
        let dimensions = terminalView.terminalDimensions
        guard dimensions.cols > 0, dimensions.rows > 0 else { return }
        let grid = terminalView.getOptimalFrameSize()
        let cellW = grid.width / CGFloat(dimensions.cols)
        let cellH = grid.height / CGFloat(dimensions.rows)
        if let raw = terminalView.getSelection() {
            let escaped = raw.replacingOccurrences(of: "\n", with: "\\n")
            selectionLabel.text = "Selected (\(raw.count)): \"\(escaped)\""
        } else {
            selectionLabel.text = "Selected: (none)"
        }
        metricsLabel.text = String(
            format: "OffsetY: %.1f  Grid: %dx%d  Cell: %.2fx%.1f",
            terminalView.contentOffset.y, dimensions.cols, dimensions.rows, cellW, cellH
        )
    }

    @objc private func scrollToTop() { terminalView.scrollTo(row: 0) }
    @objc private func scrollToMid() { terminalView.scrollTo(row: 30) }
    @objc private func scrollToBottom() { terminalView.scrollTo(row: Int.max) }
    @objc private func clearSelection() { terminalView.selectNone() }
    @objc private func dismissKeyboard() { terminalView.resignFirstResponder() }
    @objc private func closeScreen() { dismiss(animated: true) }

    @objc private func toggleNarrow() {
        isNarrow.toggle()
        terminalTrailing.constant = isNarrow ? -60 : -8
        narrowButton.setTitle(isNarrow ? "Narrow: ON" : "Narrow: OFF", for: .normal)
        view.layoutIfNeeded()
    }

    func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) {}
    func scrolled(source: SwiftTerm.TerminalView, position: Double) { updateStatus() }
    func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
    func requestOpenLink(source: SwiftTerm.TerminalView, request: TerminalLinkRequest) {}
    func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
}
#endif
