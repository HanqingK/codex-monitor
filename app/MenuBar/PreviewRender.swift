import AppKit
import SwiftUI
import MonitorCore

/// Deterministic snapshot renderer for visual regression checks. It never sends
/// notifications, never opens external links, and accepts a local JSON fixture.
@MainActor
final class PreviewRender {
    let path: String
    let fixture: String?
    let expanded: Set<String>
    /// Render the floating hover card instead of the panel.
    let cardMode: Bool
    /// Which row the card shows. Nil means the first live row.
    let cardRowId: String?
    var failed = false
    private var didWrite = false

    init(path: String, fixture: String?, expanded: Set<String> = [], cardMode: Bool = false, cardRowId: String? = nil) {
        self.path = path; self.fixture = fixture; self.expanded = expanded
        self.cardMode = cardMode; self.cardRowId = cardRowId
    }

    func render() {
        if let fixture, let data = try? Data(contentsOf: URL(fileURLWithPath: fixture)), let feed = try? JSONDecoder().decode(MonitorFeed.self, from: data) {
            let store = MonitorStore.preview(feed, expanded: expanded)
            if cardMode { drawCard(store: store) } else { draw(store: store) }
            return
        }
        let store = MonitorStore()
        let deadline = Date().addingTimeInterval(4)
        while (!store.connected && store.starting) || store.feed == nil {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            if Date() >= deadline { break }
        }
        if cardMode { drawCard(store: store) } else { draw(store: store) }
    }

    private func drawCard(store: MonitorStore) {
        let candidates = store.live + store.recent
        guard let row = candidates.first(where: { cardRowId == nil || $0.id == cardRowId }) ?? candidates.first else {
            fputs("no row to render\n", stderr); failed = true; return
        }
        let root = HoverCardView(store: store, rowId: row.id)
        let controller = NSHostingController(rootView: root)
        controller.view.frame = NSRect(x: 0, y: 0, width: CardMetrics.width, height: 400)
        controller.view.layoutSubtreeIfNeeded()
        var fitted = controller.view.fittingSize.height
        controller.view.frame = NSRect(x: 0, y: 0, width: CardMetrics.width, height: max(fitted, 100))
        controller.view.layoutSubtreeIfNeeded()
        fitted = controller.view.fittingSize.height
        let height = max(fitted, 60)
        let window = NSWindow(contentRect: NSRect(x: -2000, y: -2000, width: CardMetrics.width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentViewController = controller
        window.orderFrontRegardless()
        for _ in 0..<8 { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.025)) }
        writePNG(view: controller.view, height: height)
        window.orderOut(nil)
    }

    private func draw(store: MonitorStore) {
        let layout = PanelLayoutEngine.layout(store: store, maxHeight: PanelMetrics.maxHeight)
        let width = PanelMetrics.width
        let height = layout.panel + PanelMetrics.arrowHeight
        store.panelHeight = layout.panel
        store.listHeight = layout.list
        store.arrowX = width / 2
        let root = AnchoredPanelView(store: store, close: {})
        let controller = NSHostingController(rootView: root)
        controller.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        controller.view.layoutSubtreeIfNeeded()
        let window = NSWindow(contentRect: NSRect(x: -2000, y: -2000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentViewController = controller
        window.orderFrontRegardless()
        for _ in 0..<8 { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.025)) }
        writePNG(view: controller.view, height: height)
        window.orderOut(nil)
    }

    private func writePNG(view: NSView, height: CGFloat) {
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            do { try png.write(to: URL(fileURLWithPath: path)); print("rendered " + path + " " + String(rep.pixelsWide) + "x" + String(rep.pixelsHigh)) }
            catch { fputs("write failed\n", stderr); failed = true }
        } else { fputs("render failed\n", stderr); failed = true }
    }
}
