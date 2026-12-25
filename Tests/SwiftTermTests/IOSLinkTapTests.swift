#if os(iOS)
import UIKit
import Testing

@testable import SwiftTerm

@Suite(.serialized)
@MainActor
struct IOSLinkTapTests {
    private func makeView(_ text: String) -> TerminalView {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 160))
        view.feed(text: text)
        return view
    }

    /// The center of a cell on the first row, in the view's coordinates.
    private func point(_ view: TerminalView, col: Int) -> CGPoint {
        CGPoint(x: (CGFloat(col) + 0.5) * view.cellDimension.width,
                y: 0.5 * view.cellDimension.height)
    }

    private let detected = "go https://example.com/a?r=https%3A%2F%2Fx#f ok"

    @Test func linkRequestFindsADetectedLinkWithoutHover() {
        let view = makeView(detected)
        #expect(view.linkHighlightMode == .hover)
        let request = view.linkRequest(at: point(view, col: 10))
        #expect(request?.link == "https://example.com/a?r=https%3A%2F%2Fx#f")
        #expect(request?.isExplicit == false)
        #expect(view.linkRequest(at: point(view, col: 0)) == nil)
    }

    @Test func linkRequestFindsAnOsc8Link() {
        let view = makeView("\u{1b}]8;id=a;https://osc.example/\u{1b}\\label\u{1b}]8;;\u{1b}\\")
        let request = view.linkRequest(at: point(view, col: 2))
        #expect(request?.link == "https://osc.example/")
        #expect(request?.params == ["id": "a"])
        #expect(request?.isExplicit == true)
    }

    @Test func aTouchTapActivatesADetectedLink() {
        let view = makeView(detected)
        let request = view.linkRequestForTap(at: point(view, col: 10), touchType: .direct)
        #expect(request?.link == "https://example.com/a?r=https%3A%2F%2Fx#f")
    }

    private final class Hover: UIHoverGestureRecognizer {
        var phase: UIGestureRecognizer.State = .changed
        var point = CGPoint.zero
        override var state: UIGestureRecognizer.State {
            get { phase }
            set {}
        }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    private final class Click: TerminalTapGestureRecognizer {
        var point = CGPoint.zero
        var keys: UIKeyModifierFlags = []
        override var state: UIGestureRecognizer.State {
            get { .ended }
            set {}
        }
        override func location(in view: UIView?) -> CGPoint { point }
        override var modifierFlags: UIKeyModifierFlags { keys }
    }

    private final class Delegate: TerminalViewDelegate {
        var links: [String] = []
        var writes: [UInt8] = []
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            links.append(link)
        }
        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            writes.append(contentsOf: data)
        }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    @Test func delayedClickOpensOnceWithoutMovingANewerHighlight() throws {
        let view = makeView("https://a.example/ https://b.example/ https://c.example/")
        let delegate = Delegate()
        view.terminalDelegate = delegate
        let taps = try #require(view.gestureRecognizers?.compactMap { $0 as? TerminalTapGestureRecognizer })
        let single = try #require(taps.first { $0.numberOfTapsRequired == 1 })
        let double = try #require(taps.first { $0.numberOfTapsRequired == 2 })
        let hover = Hover()
        hover.point = point(view, col: 5)
        view.handleHover(hover)
        let first = try #require(view.linkHighlightRange)

        let click = Click()
        view.addGestureRecognizer(click)
        click.touchType = .indirectPointer
        click.point = point(view, col: 25)
        let wait = single.delegate?.gestureRecognizer?(click, shouldRequireFailureOf: double)
        #expect(wait == true)
        #expect(view.linkHighlightRange == first)
        #expect(delegate.links.isEmpty)

        hover.point = point(view, col: 43)
        view.handleHover(hover)
        let latest = try #require(view.linkHighlightRange)
        #expect(latest != first)
        view.singleTap(click)
        #expect(delegate.links == ["https://b.example/"])
        #expect(view.linkHighlightRange == latest)
    }

    @Test func clickModifierDoesNotChangeAlwaysWithModifierOutsideHover() {
        let view = makeView("\u{1b}]8;;https://a.example/\u{7}label\u{1b}]8;;\u{7}")
        view.linkHighlightMode = .alwaysWithModifier
        let click = Click()
        click.touchType = .indirectPointer
        click.keys = .command
        click.point = point(view, col: 2)
        #expect(view.linkRequestForTap(click) == nil)
        view.commandActive = true
        #expect(view.linkRequestForTap(click)?.link == "https://a.example/")
    }

    @Test(arguments: [5, 18])
    func pointerClickUsesTheNewLinkBeforeTheNextHoverUpdate(from column: Int) {
        let view = makeView("https://a.example/ https://b.example/")
        let hover = Hover()
        hover.point = point(view, col: column)
        view.handleHover(hover)

        let click = Click()
        click.touchType = .indirectPointer
        click.point = point(view, col: 25)
        #expect(!view.singleTapSkipsDoubleTapWait(click))
        #expect(view.linkRequestForTap(click)?.link == "https://b.example/")
        click.point = point(view, col: 18)
        #expect(view.linkRequestForTap(click) == nil)

        hover.phase = .ended
        view.handleHover(hover)
        click.point = point(view, col: 25)
        #expect(view.linkRequestForTap(click) == nil)
    }

    @Test func staleHoverRespectsCommandAndPreservesOsc8Parameters() {
        let view = makeView("https://a.example/ \u{1b}]8;id=b;https://b.example/\u{1b}\\label\u{1b}]8;;\u{1b}\\")
        view.linkHighlightMode = .hoverWithModifier
        let hover = Hover()
        hover.point = point(view, col: 5)
        view.handleHover(hover)
        let click = Click()
        click.touchType = .indirectPointer
        click.point = point(view, col: 21)
        #expect(view.linkRequestForTap(click) == nil)
        click.keys = .command
        let request = view.linkRequestForTap(click)
        #expect(request?.link == "https://b.example/")
        #expect(request?.params == ["id": "b"])
        #expect(request?.isExplicit == true)
    }

    @Test func staleHoverRespectsMouseTrackingAndShiftBypass() {
        let view = makeView("https://a.example/ https://b.example/\u{1b}[?1000h")
        view.allowMouseReporting = true
        let hover = Hover()
        hover.point = point(view, col: 5)
        view.handleHover(hover)
        let click = Click()
        click.touchType = .indirectPointer
        click.point = point(view, col: 25)
        #expect(view.linkRequestForTap(click) == nil)
        click.keys = .shift
        #expect(view.linkRequestForTap(click)?.link == "https://b.example/")
        view.feed(text: "\u{1b}[>1s")
        #expect(view.linkRequestForTap(click) == nil)
    }

    @Test(arguments: [false, true])
    func firstPointerClickCanOpenALinkWithoutHover(command: Bool) {
        let view = makeView(detected)
        let delegate = Delegate()
        view.terminalDelegate = delegate
        let click = Click()
        view.addGestureRecognizer(click)
        click.touchType = .indirectPointer
        click.keys = command ? .command : []
        click.point = point(view, col: 10)
        #expect(view.singleTapSkipsDoubleTapWait(click))
        #expect(view.linkRequestForTap(click) == nil)

        view.allowsLinkClicksWithoutHover = true
        #expect(!view.singleTapSkipsDoubleTapWait(click))
        view.singleTap(click)
        #expect(delegate.links == ["https://example.com/a?r=https%3A%2F%2Fx#f"])
        #expect(!view.isFirstResponder)
        #expect(view.linkHighlightRange == nil)
        click.point = point(view, col: 0)
        #expect(view.singleTapSkipsDoubleTapWait(click))
        #expect(view.linkRequestForTap(click) == nil)
    }

    @Test(arguments: [1000, 1002])
    func firstPointerClickPreservesMouseReports(mode: Int) async {
        let view = makeView(detected + "\u{1b}[?\(mode)h\u{1b}[?1006h")
        view.allowsLinkClicksWithoutHover = true
        let delegate = Delegate()
        view.terminalDelegate = delegate
        let click = Click()
        view.addGestureRecognizer(click)
        click.touchType = .indirectPointer
        click.point = point(view, col: 10)
        view.singleTap(click)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(delegate.links.isEmpty)
        #expect(String(decoding: delegate.writes, as: UTF8.self) == "\u{1b}[<0;11;1M\u{1b}[<0;11;1m")
        click.keys = .shift
        #expect(view.linkRequestForTap(click) != nil)
        view.feed(text: "\u{1b}[>1s")
        #expect(view.linkRequestForTap(click) == nil)
    }

    @Test func firstPointerClickStillRespectsTheLinkAndMousePolicies() {
        let view = makeView(detected)
        view.allowsLinkClicksWithoutHover = true
        view.linkHighlightMode = .hoverWithModifier
        let click = Click()
        click.touchType = .indirectPointer
        click.point = point(view, col: 10)
        #expect(view.linkRequestForTap(click) == nil)
        view.commandActive = true
        #expect(view.linkRequestForTap(click) == nil)
        view.commandActive = false
        click.keys = .command
        #expect(view.linkRequestForTap(click) != nil)
        view.linkHighlightMode = .always
        #expect(view.linkRequestForTap(click) == nil)

        view.linkHighlightMode = .hover
        click.keys = []
        view.selectAll(nil)
        #expect(view.hasActiveSelection)
        #expect(view.linkRequestForTap(click) == nil)
        view.clearSelection()
        view.touchLinkActivation = .none
        click.touchType = .direct
        #expect(view.linkRequestForTap(click) == nil)
    }

    @Test func aPointerClickWithoutHoverDoesNotActivateALink() {
        let view = makeView(detected)
        #expect(view.linkRequestForTap(at: point(view, col: 10), touchType: .indirectPointer) == nil)
    }

    @Test func aTouchTapDoesNotActivateALinkWhenTheHostTurnsItOff() {
        let view = makeView(detected)
        view.touchLinkActivation = .none
        #expect(view.linkRequestForTap(at: point(view, col: 10), touchType: .direct) == nil)
        // The host can still find the link for its own menu.
        #expect(view.linkRequest(at: point(view, col: 10)) != nil)
    }
}
#endif
