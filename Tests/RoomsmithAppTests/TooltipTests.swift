import AppKit
import SwiftUI
import Testing
@testable import Roomsmith

/// Asks the window which tooltip it would show at each point, the way AppKit does when the mouse rests there. That goes
/// through AppKit's private `dynamicToolTipStringAtPoint:trackingRect:` (tests only); there is no public way.
@MainActor
struct TooltipTests {
    private nonisolated static let query = NSSelectorFromString("dynamicToolTipStringAtPoint:trackingRect:")

    private func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }

    /// Tooltip texts of all SwiftUI hosts below `root`, by host class name.
    private func tooltips(in root: NSView) -> [(host: String, text: String)] {
        typealias Query = @convention(c) (NSObject, Selector, NSPoint, UnsafeMutablePointer<NSRect>) -> Unmanaged<NSString>?
        var out: [(String, String)] = []
        for v in views(root) {
            for case let owner as NSObject in v.trackingAreas.map(\.owner) where owner.responds(to: Self.query) {
                let ask = unsafeBitCast(owner.method(for: Self.query), to: Query.self)
                var found: Set<String> = [], rect = NSRect.zero
                for x in stride(from: v.bounds.minX + 2, to: v.bounds.maxX, by: 6) {
                    for y in stride(from: v.bounds.minY + 2, to: v.bounds.maxY, by: 6) {
                        if let t = ask(owner, Self.query, NSPoint(x: x, y: y), &rect)?.takeUnretainedValue() { found.insert(t as String) }
                    }
                }
                out += found.map { (String(describing: type(of: v)), $0) }
            }
        }
        return out
    }

    /// Off in the normal run: the toolbar needs a titled window, and macOS may move such a window onto the screen
    /// (QuietWindows only keeps borderless ones away). Run it alone with ROOMSMITH_WINDOW_TESTS=1 when nobody uses the Mac.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ROOMSMITH_WINDOW_TESTS"] == "1"),
          .enabled(if: NSClassFromString("NSViewDynamicToolTipManager")?.instancesRespond(to: TooltipTests.query) == true))
    func toolbarAndStatusBarControlsHaveTheirOwnTooltips() throws {
        let ws = Workspace()
        ws.active.layout = .split
        let host = NSHostingView(rootView: ContentView().environment(ws).environment(ws.active).environment(MaterialEditorState()))
        host.sceneBridgingOptions = [.all]
        let window = QuietWindows.make(width: 1500, height: 900, styleMask: [.titled, .resizable, .fullSizeContentView])
        window.contentView = host
        window.alphaValue = 0
        QuietWindows.show(window)
        for _ in 0..<30 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)); window.layoutIfNeeded() }
        let tips = tooltips(in: try #require(host.superview))
        let toolbar = tips.filter { $0.host.contains("Toolbar") }.map(\.text)
        let content = tips.filter { !$0.host.contains("Toolbar") }.map(\.text)
        // A tooltip on the group around the tool buttons used to replace all of these.
        for tool in EditorTool.pickerTools { #expect(toolbar.contains(tool.help(in: .split)), "\(tool) has no tooltip") }
        let lock = AppModel.buildingLockHelp(false)
        #expect(toolbar.contains { $0.hasPrefix(lock) })
        #expect(content.contains { $0.hasPrefix(lock) }, "status bar lock")
        for mode in SceneViewMode.allCases { #expect(content.contains(mode.help), "\(mode) has no tooltip") }
    }
}
