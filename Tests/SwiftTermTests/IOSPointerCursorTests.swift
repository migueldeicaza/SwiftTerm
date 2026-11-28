#if os(iOS)
import UIKit
import Testing

@testable import SwiftTerm

@MainActor
struct IOSPointerCursorTests {
    private let esc = "\u{1b}"

    private func makeView() -> TerminalView {
        TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    }

    @Test func supportsExpectedSubsetOfPointerShapes() {
        let view = makeView()
        let alwaysSupported: Set<MousePointerShape> = [
            .hidden, .defaultShape, .text, .verticalText, .crosshair, .cell,
        ]
        let ios15Supported: Set<MousePointerShape> = [
            .nResize, .eResize, .sResize, .wResize,
            .neResize, .nwResize, .seResize, .swResize,
            .ewResize, .nsResize, .neswResize, .nwseResize,
            .colResize, .rowResize, .move, .allScroll,
        ]
        var expected = alwaysSupported
        if #available(iOS 15, *) {
            expected.formUnion(ios15Supported)
        }
        view.withTerminal { terminal in
            for shape in MousePointerShape.allCases {
                let supported = view.supportsMousePointerShape(source: terminal, shape: shape)
                #expect(supported == expected.contains(shape))
            }
        }
    }

    @Test func regionForAndStyleForFollowOsc22State() {
        let view = makeView()
        let interaction = UIPointerInteraction(delegate: view)
        let defaultRegion = UIPointerRegion(rect: view.bounds, identifier: "default")
        let request = UIPointerRegionRequest()

        // Inactive: regionFor returns nil, styleFor returns nil.
        #expect(view.currentMousePointerShape == nil)
        #expect(view.pointerInteraction(interaction, regionFor: request, defaultRegion: defaultRegion) == nil)
        #expect(view.pointerInteraction(interaction, styleFor: defaultRegion) == nil)

        // none -> regionFor returns defaultRegion, styleFor returns hidden style.
        view.feed(text: "\(esc)]22;none\(esc)\\")
        #expect(view.currentMousePointerShape == .hidden)
        let hiddenRegion = view.pointerInteraction(interaction, regionFor: request, defaultRegion: defaultRegion)
        #expect(hiddenRegion === defaultRegion)
        let hiddenStyle = view.pointerInteraction(interaction, styleFor: defaultRegion)
        #expect(hiddenStyle != nil)

        // text -> regionFor returns defaultRegion, styleFor returns a beam style (distinct from hidden).
        view.feed(text: "\(esc)]22;text\(esc)\\")
        #expect(view.currentMousePointerShape == .text)
        #expect(view.pointerInteraction(interaction, regionFor: request, defaultRegion: defaultRegion) === defaultRegion)
        let textStyle = view.pointerInteraction(interaction, styleFor: defaultRegion)
        #expect(textStyle != nil)
        #expect(textStyle != hiddenStyle)

        // iOS 15+ resize and move accessories return non-nil styles with accessories.
        if #available(iOS 15, *) {
            view.feed(text: "\(esc)]22;ne-resize\(esc)\\")
            let neStyle = view.pointerInteraction(interaction, styleFor: defaultRegion)
            #expect(neStyle?.accessories.count == 1)

            view.feed(text: "\(esc)]22;col-resize\(esc)\\")
            let colStyle = view.pointerInteraction(interaction, styleFor: defaultRegion)
            #expect(colStyle?.accessories.count == 2)

            view.feed(text: "\(esc)]22;move\(esc)\\")
            let moveStyle = view.pointerInteraction(interaction, styleFor: defaultRegion)
            #expect(moveStyle?.accessories.count == 4)
        }

        // Reset -> regionFor and styleFor return nil.
        view.resetMousePointerShapes()
        #expect(view.currentMousePointerShape == nil)
        #expect(view.pointerInteraction(interaction, regionFor: request, defaultRegion: defaultRegion) == nil)
        #expect(view.pointerInteraction(interaction, styleFor: defaultRegion) == nil)
    }

    @Test func hiddenOverrideRespectsShiftCaptureAndDisablingSelectionGesture() {
        let view = makeView()
        let interaction = UIPointerInteraction(delegate: view)
        let defaultRegion = UIPointerRegion(rect: view.bounds, identifier: "default")

        view.feed(text: "\(esc)[?1003h\(esc)]22;none\(esc)\\")
        let hiddenStyle = view.pointerInteraction(interaction, styleFor: defaultRegion)
        #expect(hiddenStyle != nil)

        // When Shift is held without Shift capture, styleFor reveals a beam instead of hidden.
        view.lastPointerModifiers = .shift
        let revealedStyle = view.pointerInteraction(interaction, styleFor: defaultRegion)
        #expect(revealedStyle != nil)
        #expect(revealedStyle != hiddenStyle)

        // When the app captures Shift (XTSHIFTESCAPE), Shift no longer reveals the beam.
        view.feed(text: "\(esc)[>1s")
        let capturedStyle = view.pointerInteraction(interaction, styleFor: defaultRegion)
        #expect(capturedStyle == hiddenStyle)

        // Disabling the selection pan gesture mid-drag clears the local drag override.
        view.lastPointerModifiers = []
        view.isLocalPointerSelectionDrag = true
        #expect(view.pointerInteraction(interaction, styleFor: defaultRegion) != hiddenStyle)
        view.disableSelectionPanGesture()
        #expect(view.pointerInteraction(interaction, styleFor: defaultRegion) == hiddenStyle)
    }
}
#endif
