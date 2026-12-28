import MonitorCore
import AppKit
import SwiftUI

// Native desktop host. A floating panel is the reliable primary entry, with a
// compact NSStatusItem shortcut for roomy menu bars. Refreshing is read-only.

@MainActor
enum BrandGlyph {
    /// The menu bar, panel title and offscreen preview share one template PNG.
    static let statusSize = NSSize(width: 16, height: 16)

    private static func resourceURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "MenuGlyph", withExtension: "png") { return bundled }
        let source = URL(fileURLWithPath: #filePath)
        let candidate = source.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/MenuGlyph.png")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    private static func template(_ img: NSImage) -> NSImage {
        img.isTemplate = true
        return img
    }

    static func statusImage() -> NSImage {
        if let url = resourceURL(), let img = NSImage(contentsOf: url) {
            img.size = statusSize
            return template(img)
        }
        let image = NSImage(size: statusSize, flipped: false) { _ in
            let p = NSBezierPath()
            p.lineWidth = 2
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            let pts: [(CGFloat, CGFloat)] = [(1, 9), (5, 9), (7.5, 14), (10.5, 3), (13.5, 9.5), (19, 9.5)]
            p.move(to: NSPoint(x: pts[0].0, y: pts[0].1))
            for q in pts.dropFirst() { p.line(to: NSPoint(x: q.0, y: q.1)) }
            NSColor.black.setStroke()
            p.stroke()
            return true
        }
        return template(image)
    }

    static func titleImage() -> NSImage {
        let image = resourceURL().flatMap { NSImage(contentsOf: $0) } ?? statusImage()
        return template(image)
    }
}

enum PanelAppearance: String, CaseIterable {
    case system, mist, midnight

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .mist: return "雾蓝（浅色）"
        case .midnight: return "午夜紫（深色）"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .mist: return NSAppearance(named: .aqua)
        case .midnight: return NSAppearance(named: .darkAqua)
        }
    }
}

enum ConversationTab: String, CaseIterable {
    case recent = "最近会话"
    case unread = "未读"
    case flagged = "已标记"
}

/// The application owns recovery of its loopback feed. Let the HTTP server's
/// bind enforce single-instance operation, and reuse any already running feed.
@MainActor
private final class LocalFeedService {
    private var process: Process?
    private var nextAttempt: TimeInterval = 0

    func connectionFailed(_ error: Error) {
        // A slow snapshot or HTTP error can occur while the service is healthy.
        guard (error as? URLError)?.code == .cannotConnectToHost else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard process?.isRunning != true, now >= nextAttempt else { return }
        nextAttempt = now + 5
        guard let script = Bundle.main.url(forResource: "server", withExtension: "py", subdirectory: "Backend") else {
            NSLog("Codex Monitor: bundled backend is missing")
            return
        }
        let fm = FileManager.default
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let candidates = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
            + path.split(separator: ":").filter { $0.hasPrefix("/") }.map { String($0) + "/python3" }
            + ["/usr/bin/python3"]
        guard let python = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            NSLog("Codex Monitor: Python 3 is unavailable")
            return
        }
        do {
            let directory = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Codex Monitor", isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let log = directory.appendingPathComponent("server.log")
            if !fm.fileExists(atPath: log.path) {
                fm.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let output = try FileHandle(forWritingTo: log)
            defer { try? output.close() }
            try output.seekToEnd()
            let child = Process()
            child.executableURL = URL(fileURLWithPath: python)
            child.arguments = ["-B", script.path]
            child.currentDirectoryURL = script.deletingLastPathComponent()
            child.standardInput = FileHandle.nullDevice
            child.standardOutput = output
            child.standardError = output
            try child.run()
            process = child
        } catch {
            NSLog("Codex Monitor: could not start backend: %@", error.localizedDescription)
        }
    }
}

@MainActor
final class MonitorStore: ObservableObject {
    @Published private(set) var feed: MonitorFeed? {
        didSet {
            recent = feed.map { MonitorRules.recentRows($0.rows, now: $0.now) } ?? []
            rebuildHistory()
        }
    }
    @Published private(set) var connected = false
    @Published private(set) var starting = true
    @Published private(set) var failures = 0
    @Published var filter: String = ProjectFilter.all {
        didSet {
            guard oldValue != filter else { return }
            resetPages()
        }
    }
    @Published var searchText: String = "" {
        didSet {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard query != searchQuery else { return }
            searchQuery = query
            historyPage = 0
            rebuildHistory()
            if searchVisible { onSearchChange?() }
        }
    }
    @Published private(set) var searchVisible = false
    @Published private(set) var searchFocusRequest = 0
    var onSearchChange: (() -> Void)?
    @Published private(set) var displayNow: Double = Date().timeIntervalSince1970
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var openingId: String?
    @Published private(set) var openHint: String?
    @Published private(set) var account: AccountSnapshot?
    private(set) var accountLoaded = false
    private var accountRequestInFlight = false
    private var accountRequested = false
    private var accountTicks = 0
    @Published var expanded: Set<String> = []
    /// The row the pointer is resting on. The delegate turns it into the
    /// floating detail card that follows the pointer.
    @Published var hoverCardId: String?
    /// Wired by the app delegate; fires whenever the hovered row changes.
    var onHoverChange: ((String?) -> Void)?
    /// Panel geometry lives in the store so the hosting view can survive a
    /// relayout. Swapping the root view would tear down the SwiftUI tree and
    /// drop the row hover tracking along with it.
    @Published var panelHeight: CGFloat = 320
    @Published var listHeight: CGFloat = 180
    @Published var arrowX: CGFloat = PanelMetrics.width / 2

    private var timer: Timer?
    private let localFeedService: LocalFeedService?
    private let endpoint = URL(string: "http://127.0.0.1:8765/api")!
    private let accountEndpoint = URL(string: "http://127.0.0.1:8765/api/account")!
    private var requestInFlight = false
    private var tick = 0
    private var openHintTask: Task<Void, Never>?

    init(autoRefresh: Bool = true, preferences: UserDefaults? = nil) {
        self.localFeedService = autoRefresh ? LocalFeedService() : nil
        let defaults = preferences ?? (autoRefresh ? UserDefaults.standard : nil)
        self.defaults = defaults
        self.look = PanelAppearance(rawValue: defaults?.string(forKey: "panelAppearance") ?? "") ?? .system
        self.flagged = Set(defaults?.stringArray(forKey: "followUpThreads") ?? [])
        self.flaggedAt = defaults?.dictionary(forKey: "followUpTimes") as? [String: Double] ?? [:]
        self.openedAt = defaults?.dictionary(forKey: "monitorOpenTimes") as? [String: Double] ?? [:]
        self.unreadSince = defaults?.object(forKey: "unreadSince") as? Double
        // Tests build a store without starting a network request.
        if autoRefresh { refresh() }
        tick = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.freezePreview {
                    self.displayNow = Date().timeIntervalSince1970
                    if let feed = self.feed { self.displayNow = max(self.displayNow, feed.now) }
                    self.tick += 1
                    if self.accountRequested && !self.freezePreview && self.tick % 2 == 0 {
                        self.refreshAccount()
                    }
                    if MonitorStore.shouldPoll(tick: self.tick, connected: self.connected) {
                        self.refresh()
                    }
                }
            }
        }
    }

    func refresh() {
        refreshAccount()
        guard !freezePreview, !requestInFlight else { return }
        requestInFlight = true
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 3)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let result: Result<MonitorFeed, Error> = {
                if let error { return .failure(error) }
                guard let response = response as? HTTPURLResponse, response.statusCode == 200, let data else {
                    return .failure(NSError(domain: "Monitor", code: 1, userInfo: [NSLocalizedDescriptionKey: "本机监控返回异常"]))
                }
                do { return .success(try JSONDecoder().decode(MonitorFeed.self, from: data)) }
                catch { return .failure(error) }
            }()
            Task { @MainActor [weak self] in self?.finish(result) }
        }.resume()
    }

    /// The quota endpoint is local and returns its last snapshot immediately.
    /// Automatic polling is throttled to two seconds here and 60 seconds in the
    /// service, while the request only targets the loopback monitor itself.
    func refreshAccount() {
        guard !freezePreview, !accountRequestInFlight else { return }
        accountRequested = true
        accountRequestInFlight = true
        var request = URLRequest(url: accountEndpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 3)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let next: AccountSnapshot? = {
                guard error == nil, let response = response as? HTTPURLResponse, response.statusCode == 200, let data else { return nil }
                return try? JSONDecoder().decode(AccountSnapshot.self, from: data)
            }()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.accountRequestInFlight = false
                if let next {
                    self.account = next
                    self.accountLoaded = true
                }
            }
        }.resume()
    }

    func refreshAccountNow() {
        guard !freezePreview else { return }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8765/account/refresh")!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.setValue("account", forHTTPHeaderField: "X-Monitor")
        request.setValue("http://127.0.0.1:8765", forHTTPHeaderField: "Origin")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            Task { @MainActor [weak self] in
                guard let self, error == nil, let response = response as? HTTPURLResponse, response.statusCode == 202,
                      let data, let next = try? JSONDecoder().decode(AccountSnapshot.self, from: data) else { return }
                self.account = next
            }
        }.resume()
    }

    /// Poll cadence driven by the 1 Hz timer. While the service is connected
    /// hit /api every 3rd tick (every 3 s, matching the footer), and while it
    /// is down keep the original retry every 2nd tick.
    static func shouldPoll(tick: Int, connected: Bool) -> Bool {
        guard tick > 0 else { return false }
        return connected ? tick % 3 == 0 : tick % 2 == 0
    }

    private func finish(_ result: Result<MonitorFeed, Error>) {
        requestInFlight = false
        starting = false
        switch result {
        case .success(let next):
            guard next.version == 3 else { failures += 1; connected = false; return }
            if let previous = feed, next.now < previous.now { return }
            feed = next
            connected = true
            failures = 0
            lastRefresh = Date()
            displayNow = max(displayNow, next.now)
            if filter != ProjectFilter.none && filter != ProjectFilter.all && !(next.projects ?? []).contains(where: { $0.id == filter }) { filter = ProjectFilter.all }
            // Forget expansion state for conversations that have ended, while
            // preserving it across the every-3-second refresh for live ones.
            let liveIds = Set(MonitorRules.liveRows(next.rows).map(\.id))
            if !expanded.isSubset(of: liveIds) { expanded.formIntersection(liveIds) }
        case .failure(let error):
            localFeedService?.connectionFailed(error)
            failures += 1
            if failures >= 5 { connected = false }
        }
    }

    func open(_ row: TaskRow, parent: Bool = false) {
        guard row.canOpenInCodex else { return }
        guard openingId == nil else { return }
        guard let id = parent ? row.parentThreadId?.nonempty : row.id else { return }
        openingId = id
        openHint = nil
        openHintTask?.cancel()
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8765/open/\(id)")!, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.setValue("open", forHTTPHeaderField: "X-Monitor")
        request.setValue("http://127.0.0.1:8765", forHTTPHeaderField: "Origin")
        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            Task { @MainActor in
                guard let self else { return }
                let status = (response as? HTTPURLResponse)?.statusCode
                if error == nil, status == 204 {
                    self.openingId = nil
                    self.recordOpen(id)
                    self.flash("已交给 Codex 打开")
                } else {
                    self.openingId = nil
                    self.flash("打开失败，请确认 Codex 客户端可用")
                }
            }
        }.resume()
    }

    func toggleExpanded(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// Remember which row the pointer is over, so the delegate can float the
    /// detail card next to it.
    func setHover(_ id: String, inside: Bool) {
        let next: String? = inside ? id : (hoverCardId == id ? nil : hoverCardId)
        guard next != hoverCardId else { return }
        hoverCardId = next
        onHoverChange?(next)
    }

    func row(id: String) -> TaskRow? { live.first { $0.id == id } ?? recent.first { $0.id == id } }

    var freezePreview = false
    func loadPreview(_ sample: MonitorFeed, expanded: Set<String> = []) {
        feed = sample
        account = sample.account
        connected = true
        starting = false
        displayNow = sample.now
        self.expanded = expanded
        freezePreview = true
    }

    private func flash(_ message: String) {
        openHint = message
        openHintTask?.cancel()
        openHintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.openHint = nil }
        }
    }

    static func preview(_ sample: MonitorFeed, expanded: Set<String> = []) -> MonitorStore {
        let store = MonitorStore(autoRefresh: false)
        store.feed = sample
        store.account = sample.account
        store.connected = true
        store.starting = false
        store.displayNow = sample.now
        store.expanded = expanded
        store.freezePreview = true
        return store
    }

    var showsOfflineNotice: Bool {
        (!connected && feed != nil) || (connected && (feed?.delayed ?? 0) >= 30)
    }

    var live: [TaskRow] { MonitorRules.liveRows(feed?.rows ?? []) }
    var shown: [TaskRow] {
        MonitorRules.filtered(live, projectId: filter).filter { matchesSearch($0) }
    }
    private(set) var searchQuery = ""

    private func matchesSearch(_ row: TaskRow) -> Bool {
        let query = searchQuery
        guard !query.isEmpty else { return true }
        return row.title.localizedCaseInsensitiveContains(query)
            || row.displayProject.localizedCaseInsensitiveContains(query)
    }

    private let defaults: UserDefaults?
    private var unreadSince: Double?
    @Published private(set) var flagged: Set<String>
    @Published var look: PanelAppearance {
        didSet {
            defaults?.set(look.rawValue, forKey: "panelAppearance")
            onAppearanceChange?(look.appearance)
        }
    }
    var onAppearanceChange: ((NSAppearance?) -> Void)?

    @Published var conversationTab: ConversationTab = .recent {
        didSet {
            guard oldValue != conversationTab else { return }
            historyPage = 0
            pageBeforeSearch = nil
        }
    }
    @Published var historyPage = 0
    @Published var includeClosed = false {
        didSet {
            historyPage = 0
            rebuildHistory()
        }
    }
    private(set) var recent: [TaskRow] = []
    private(set) var history: [TaskRow] = []
    private(set) var unreadRows: [TaskRow] = []
    private(set) var flaggedRows: [TaskRow] = []
    private(set) var unreadIDs: Set<String> = []
    private(set) var hasClosed = false
    private var flaggedAt: [String: Double]
    private var openedAt: [String: Double]
    // Keep sorting separate from the live dots. A receipt can clear the dot
    // immediately without moving the row under the pointer.
    private var panelPriority: Set<String>?
    private var panelOpenTimes: [String: Double]?
    private var pageBeforeSearch: Int?
    private let pageSize = 8

    var visibleHistory: [TaskRow] {
        switch conversationTab {
        case .recent: return history
        case .unread: return unreadRows
        case .flagged: return flaggedRows
        }
    }

    var historyPages: Int { max(1, (visibleHistory.count + pageSize - 1) / pageSize) }
    var recentShown: [TaskRow] { Array(visibleHistory.dropFirst(historyPage * pageSize).prefix(pageSize)) }

    func beginPanel() {
        panelPriority = []
        panelOpenTimes = openedAt
        rebuildHistory()
    }

    func endPanel() {
        panelPriority = nil
        panelOpenTimes = nil
        endSearch()
        conversationTab = .recent
        resetPages()
    }

    private func resetPages() {
        includeClosed = false
        pageBeforeSearch = nil
    }

    func beginSearch() {
        searchFocusRequest += 1
        guard !searchVisible else { return }
        pageBeforeSearch = historyPage
        searchVisible = true
        onSearchChange?()
    }

    func endSearch() {
        guard searchVisible else { return }
        searchVisible = false
        searchText = ""
        if let page = pageBeforeSearch {
            historyPage = min(page, historyPages - 1)
            pageBeforeSearch = nil
        }
        onSearchChange?()
    }

    func recordOpen(_ id: String) {
        openedAt[id] = Date().timeIntervalSince1970
        defaults?.set(openedAt, forKey: "monitorOpenTimes")
    }

    func toggleFlag(_ id: String) {
        if flagged.insert(id).inserted {
            flaggedAt[id] = Date().timeIntervalSince1970
        } else {
            flagged.remove(id)
            flaggedAt.removeValue(forKey: id)
        }
        defaults?.set(flagged.sorted(), forKey: "followUpThreads")
        defaults?.set(flaggedAt, forKey: "followUpTimes")
        rebuildHistory()
        setHover(id, inside: false)
    }

    private func rebuildHistory() {
        guard let feed else { return }
        // Fixed at first use. A rolling cutoff would silently drop unread work.
        let cutoff = unreadSince ?? (feed.now - 7 * 86400)
        if unreadSince == nil {
            unreadSince = cutoff
            defaults?.set(cutoff, forKey: "unreadSince")
        }
        let matches = MonitorRules.filtered(recent, projectId: filter).filter(matchesSearch)
        hasClosed = matches.contains { $0.sideTabClosed }
        unreadRows = matches.filter { row in
            !row.sideTabClosed && (row.manualUnread == true ||
                (row.unread == true && (row.completedEnd ?? 0) >= cutoff))
        }
        unreadIDs = Set(unreadRows.map(\.id))
        // Stable sort leaves pre-existing flags in completion order.
        flaggedRows = matches.filter { flagged.contains($0.id) }.sorted {
            (flaggedAt[$0.id] ?? 0) > (flaggedAt[$1.id] ?? 0)
        }

        panelPriority?.formUnion(unreadIDs)
        let priority = panelPriority ?? unreadIDs
        let opens = panelOpenTimes ?? openedAt
        let visible = includeClosed ? matches : matches.filter { !$0.sideTabClosed }
        history = visible.sorted { lhs, rhs in
            let leftFirst = priority.contains(lhs.id)
            let rightFirst = priority.contains(rhs.id)
            if leftFirst != rightFirst { return leftFirst }
            return max(lhs.completedEnd ?? 0, opens[lhs.id] ?? 0)
                > max(rhs.completedEnd ?? 0, opens[rhs.id] ?? 0)
        }
        if historyPage >= historyPages { historyPage = historyPages - 1 }
    }

    /// Everything whose change can alter what the panel renders or how tall it
    /// is: row membership, order, phases, statuses, titles, projects, model
    /// names, notes, ETA metadata, expansion, filters, project names, hints
    /// and the connection state shown in the footer.
    ///
    /// Ticking values (elapsed seconds, phase seconds, remaining-time phrases
    /// and the absolute ETA range) are deliberately NOT included: SwiftUI
    /// redraws them every second from `displayNow` in place, and rebuilding
    /// the hosting view every second would reset scroll and flicker.
    func panelContentSignature(now: Double) -> String {
        var parts: [String] = []
        for row in shown {
            let model = row.presentation(now: now)
            let etaPresence = (row.eta != nil && row.etaRange(now: now) != nil) ? "eta" : "no-eta"
            let etaHelp = row.eta.map { "\($0.n)|\($0.same ? "same" : "cross")" } ?? ""
            let operation = [row.operation?.kind ?? "", row.operation?.name ?? "", row.operation?.target ?? "", row.operation?.title ?? ""].joined(separator: "|")
            var fields: [String] = []
            fields.append(row.id)
            fields.append(row.title)
            fields.append(row.displayProject)
            fields.append(row.sideTabLabel)
            fields.append(String(row.kind.rawValue))
            fields.append(row.statusText)
            fields.append(model.phase)
            fields.append(model.detail)
            fields.append(row.phaseSummary(now: now))
            fields.append(row.label ?? "")
            fields.append(row.detail ?? "")
            fields.append(etaPresence)
            fields.append(etaHelp)
            fields.append(openingId == row.id ? "opening" : "")
            if expanded.contains(row.id) {
                fields.append(String(describing: row.startTime))
                fields.append(row.stage?.hint ?? "")
                fields.append(row.displayNote ?? "")
                fields.append(row.model ?? "")
                fields.append(row.effort ?? "")
                fields.append(operation)
            }
            parts.append(fields.joined(separator: "\u{1F}"))
        }
        for row in recentShown {
            parts.append(unreadIDs.contains(row.id) ? "unread" : "")
            parts.append(flagged.contains(row.id) ? "flagged" : "")
            var fields: [String] = []
            fields.append(row.id)
            fields.append(row.title)
            fields.append(row.displayProject)
            fields.append(row.sideTabLabel)
            fields.append(row.completedTurn?.status ?? "")
            fields.append(String(row.completedEnd ?? 0))
            fields.append(String(row.completedTurn?.duration ?? 0))
            fields.append(openingId == row.id ? "opening" : "")
            parts.append(fields.joined(separator: "\u{1F}"))
        }
        parts.append("\(conversationTab.rawValue):\(unreadRows.count):\(flaggedRows.count):\(hasClosed)")
        parts.append("history:\(history.count):\(historyPage):\(includeClosed)")
        parts.append(filter)
        parts.append(searchQuery)
        parts.append(searchVisible ? "search:open" : "search:closed")
        parts.append((feed?.projects ?? []).map { $0.name }.joined(separator: "\u{1E}"))
        parts.append(accountLayoutSignature)
        parts.append(openHint ?? "")
        parts.append(expanded.sorted().joined(separator: ","))
        parts.append(showsOfflineNotice ? "notice" : "clean")
        parts.append(String(feed?.delayed ?? -1))
        parts.append(String(connected))
        return parts.joined(separator: "\u{1D}")
    }

    /// The card is measured by the layout engine, so update it when its values,
    /// error text or refreshing indicator changes. Ticking countdown labels
    /// redraw in place and do not trigger a panel rebuild.
    var accountLayoutSignature: String {
        guard let account else { return accountLoaded ? "loaded-empty" : "loading" }
        let identity = [account.account?.email ?? "", account.account?.plan ?? ""].joined(separator: "|")
        let windows = (account.quota?.windows ?? []).map {
            [String($0.slot), String($0.usedPercent), String($0.durationMinutes ?? -1), String($0.resetsAt ?? -1)].joined(separator: ":")
        }.joined(separator: ",")
        return [account.state, identity, windows, account.message ?? "", account.code ?? "",
                account.stale == true ? "stale" : "fresh", account.refreshing == true ? "refreshing" : "idle",
                account.quota?.limited.map { $0 ? "limited" : "allowed" } ?? "no-signal"].joined(separator: "#")
    }
    var presentation: StatusPresentation {
        MonitorRules.status(feed: feed, connected: connected, starting: starting, failedAttempts: failures, now: displayNow)
    }
    var canOpenCodex: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") != nil }
    func openCodex() { NSWorkspace.shared.openApplication(at: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")!, configuration: .init(), completionHandler: nil) }
}

extension MonitorStore {
    /// Runtime-free UI state checks; useful in `--selftest` and offscreen renders.
    func selectProject(_ project: String) { filter = project }
}

/// A non-activating panel can receive search keystrokes while keeping the
/// user's application active. Only the main panel is made key, never the hover card.
@MainActor
final class AnchorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Where the panel body and its pointer go. `panelX` and `arrowX` are global
/// AppKit x coordinates (negative on a display placed left of the primary),
/// `panelTop` is the top edge of the window in that screen's coordinates.
/// Pure maths, so it can be checked without a display or a window.
struct PanelPlacement: Equatable {
    let panelX: CGFloat
    let panelWidth: CGFloat
    let panelTop: CGFloat
    /// Pointer tip in the panel's own 0...panelWidth coordinates.
    let arrowX: CGFloat

    func windowFrame(height: CGFloat) -> CGRect {
        CGRect(x: panelX, y: panelTop - height, width: panelWidth, height: height)
    }
}

enum PanelPlacementMath {
    /// Gap kept between the panel and the usable screen edge.
    static let screenEdgeMargin: CGFloat = 8
    /// How far the pointer stays away from the rounded body corners.
    static let arrowCornerInset: CGFloat = 12

    /// Rules
    /// 1. Centre the body under the status item.
    /// 2. Shift it just enough to keep the whole panel inside the screen's
    ///    visibleFrame, leaving `screenEdgeMargin` on each side.
    /// 3. If the screen cannot fit the panel plus those margins (including a
    ///    screen narrower than the panel itself), centre the panel on the
    ///    screen so it overhangs evenly instead of being pushed off one side.
    /// 4. On wider panels the pointer tip aims at the status item's centre;
    ///    when the panel had to be clamped the pointer is clamped to
    ///    `cornerRadius + arrowCornerInset` from the rounded corners.
    /// 5. The window top sits exactly at `visibleFrame.maxY`, just under the
    ///    menu bar, and the body extends downward by the measured height.
    static func computePanelPlacement(anchor: CGRect, visibleFrame: CGRect, panelWidth: CGFloat = PanelMetrics.width) -> PanelPlacement {
        let width = max(0, panelWidth)
        let centred = anchor.midX - width / 2
        let minX = visibleFrame.minX + screenEdgeMargin
        let maxX = visibleFrame.maxX - width - screenEdgeMargin
        let x: CGFloat
        if maxX >= minX {
            x = min(max(centred, minX), maxX)
        } else {
            x = visibleFrame.midX - width / 2
        }
        // Pointer tip: aim at the item centre, then keep it away from the
        // rounded corners. On a panel too narrow for both insets, use the
        // middle so the pointer never leaves the body.
        let inset = min(PanelMetrics.cornerRadius + arrowCornerInset, width / 2)
        let maxArrow = max(width - inset, inset)
        let arrow = min(max(anchor.midX - x, inset), maxArrow)
        return PanelPlacement(panelX: x, panelWidth: width, panelTop: visibleFrame.maxY, arrowX: arrow)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private var panel: AnchorPanel?
    private var panelHost: NSHostingView<AnchoredPanelView>?
    private let store = MonitorStore()
    private var timer: Timer?
    private var capturePath: String?
    private var lastSignature = ""
    private var didCapture = false
    private var previewMode = false
    private var outsideClickMonitor: Any?
    private var localEventMonitor: Any?
    private var layoutSignature = ""
    private var cardPanel: AnchorPanel?
    private var cardHost: NSHostingView<HoverCardView>?
    private var cardRowId: String?
    private var cardAnchor: CGPoint?
    private var cardHideWork: DispatchWorkItem?
    private var cardSize: CGSize = .zero
    private var pointerTimer: Timer?
    private var statusItemAutosaveName: NSStatusItem.AutosaveName {
        NSStatusItem.AutosaveName("codex-monitor-primary")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu-bar utility: no Dock tile, no arbitrary desktop window. The only
        // surface is an anchored popover owned by the status-bar item.
        NSApp.setActivationPolicy(.accessory)

        NSApp.appearance = store.look.appearance
        store.onAppearanceChange = { NSApp.appearance = $0 }
        ensureVisibleStatusItem()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = statusItemAutosaveName
        item.isVisible = true
        if let button = item.button {
            button.image = BrandGlyph.statusImage()
            button.image?.isTemplate = true
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.title = ""
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseUp])
            button.font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.toolTip = "Codex Monitor · 本机任务"
            button.setAccessibilityLabel("Codex Monitor")
        }
        render()
        store.onSearchChange = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.panel?.isVisible == true else { return }
                self.refreshPanel()
            }
        }
        store.onHoverChange = { [weak self] id in
            Task { @MainActor in self?.hoverCardChanged(id) }
        }
        pointerTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickHoverCard() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.logAnchorDiagnostics() }
        if let index = CommandLine.arguments.firstIndex(of: "--capture"), CommandLine.arguments.indices.contains(index + 1) {
            capturePath = CommandLine.arguments[index + 1]
        }
        if let index = CommandLine.arguments.firstIndex(of: "--demo"), CommandLine.arguments.indices.contains(index + 1) {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
                let feed = try JSONDecoder().decode(MonitorFeed.self, from: data)
                let expanded = Set((CommandLine.arguments.firstIndex(of: "--expanded").flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil } ?? "").split(separator: ",").map(String.init))
                store.loadPreview(feed, expanded: expanded)
                previewMode = true
                showPanel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.captureIfNeeded() }
            } catch { fputs("demo load failed: \(error)\n", stderr) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.render(); self?.captureIfNeeded() }
        }
    }

    /// macOS stores a status item's preferred position under this key. Seeding
    /// a right-side ordinal on first launch keeps the icon out of the automatic
    /// overflow lane on crowded menu bars; afterwards the system owns placement.
    private func ensureVisibleStatusItem() {
        let positionKey = "NSStatusItem Preferred Position " + statusItemAutosaveName
        let visibleKey = "NSStatusItem Visible " + statusItemAutosaveName
        let defaults = UserDefaults.standard
        if defaults.object(forKey: positionKey) == nil { defaults.set(130, forKey: positionKey) }
        defaults.set(true, forKey: visibleKey)
    }

    func render() {
        guard let button = item.button else { return }
        let p = store.presentation
        let active = store.live.filter { $0.kind == .working || $0.kind == .finishing }
        let waiting = store.live.filter { $0.kind == .waitingForYou }.count
        let quiet = store.live.filter { $0.kind == .quiet || $0.kind == .other }.count
        let label: String
        if store.feed != nil, p.tone == .working, waiting == 0, quiet == 0 {
            let longest = active.map { $0.elapsed(now: store.displayNow) }.max() ?? 0
            label = String(active.count) + " · " + MonitorRules.compactElapsed(longest)
        } else {
            label = p.title
        }
        if button.toolTip != "Codex Monitor · " + p.tooltip { button.toolTip = "Codex Monitor · " + p.tooltip }
        button.setAccessibilityLabel("Codex Monitor，" + label + "。" + p.tooltip)
        button.setAccessibilityValue(label)
        if previewMode { button.toolTip = "Codex Monitor · 示例数据" }
        if let panel, panel.isVisible { refreshPanel() }
    }

    /// Rebuild the panel only when its content actually changed, so the list
    /// keeps its scroll position and the window does not flicker.
    private func refreshPanel() {
        let signature = layoutSignatureValue()
        guard signature != layoutSignature else { return }
        layoutSignature = signature
        applyLayout()
    }

    private func layoutSignatureValue() -> String {
        store.panelContentSignature(now: store.displayNow)
    }

    @objc private func togglePopover() {
        if let panel, panel.isVisible { hidePanel() } else { showPanel() }
    }

    /// Clicking the icon after the system moved the item into its overflow area
    /// still opens the panel; the user should never have to hunt for a hidden
    /// glyph.
    @objc func openFromMenuBar(_ sender: Any?) { showPanel() }

    private func showPanel() {
        store.beginPanel()
        store.refresh()
        let preLayout = PanelLayoutEngine.layout(store: store, maxHeight: PanelMetrics.maxHeight)
        store.panelHeight = preLayout.panel
        store.listHeight = preLayout.list
        if panel == nil {
            let host = NSHostingView(rootView: AnchoredPanelView(store: store, close: { [weak self] in self?.hidePanel() }))
            let p = AnchorPanel(contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.width, height: 320), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = false
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .popUpMenu
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            p.isMovable = false
            p.isMovableByWindowBackground = false
            p.contentView = host
            host.autoresizingMask = [.width, .height]
            panel = p
            panelHost = host
        }
        layoutSignature = ""
        applyLayout()
        panelHost?.layoutSubtreeIfNeeded()
        panel?.displayIfNeeded()
        // Reveal only after SwiftUI has consumed the published geometry and the
        // first rows, so the inconsistent measure-then-pin frame is never seen.
        panel?.alphaValue = 0
        panel?.orderFrontRegardless()
        panel?.makeKey()
        installOutsideClickMonitor()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            self.applyLayout()
            self.panelHost?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            panel.alphaValue = 1
        }
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        store.endPanel()
        hideHoverCard()
        removeOutsideClickMonitor()
    }

    // MARK: Hover card

    /// A row came under the pointer. Float the detail card next to it; the
    /// pointer tracker closes it again once the pointer leaves both.
    private func hoverCardChanged(_ id: String?) {
        guard let id, let row = store.row(id: id) else { return }
        cardHideWork?.cancel()
        cardHideWork = nil
        cardAnchor = NSEvent.mouseLocation
        showHoverCard(for: row)
    }

    private func showHoverCard(for row: TaskRow) {
        guard panel?.isVisible == true else { return }
        if cardPanel == nil { makeHoverCardPanel() }
        guard let cardPanel, let cardHost else { return }
        if cardRowId != row.id {
            cardRowId = row.id
            cardHost.rootView = HoverCardView(store: store, rowId: row.id)
        }
        measureHoverCard()
        positionHoverCard()
        cardPanel.orderFrontRegardless()
    }

    private func makeHoverCardPanel() {
        let host = NSHostingView(rootView: HoverCardView(store: store, rowId: ""))
        let p = AnchorPanel(contentRect: NSRect(x: 0, y: 0, width: CardMetrics.width, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isMovable = false
        p.isMovableByWindowBackground = false
        p.contentView = host
        host.autoresizingMask = [.width, .height]
        cardPanel = p
        cardHost = host
    }

    /// Size the card to its content, the way the main panel sizes itself.
    private func measureHoverCard() {
        guard let cardHost, let cardPanel else { return }
        cardHost.frame = NSRect(origin: .zero, size: CGSize(width: CardMetrics.width, height: 400))
        cardHost.layoutSubtreeIfNeeded()
        var fitted = cardHost.fittingSize.height
        cardHost.frame = NSRect(origin: .zero, size: CGSize(width: CardMetrics.width, height: max(fitted, 120)))
        cardHost.layoutSubtreeIfNeeded()
        fitted = cardHost.fittingSize.height
        cardSize = CGSize(width: CardMetrics.width, height: max(fitted, 60))
        cardPanel.setFrame(CGRect(origin: cardPanel.frame.origin, size: cardSize), display: false)
        cardHost.layoutSubtreeIfNeeded()
    }

    /// Put the card left of the panel, with its top just above the pointer.
    private func positionHoverCard() {
        guard let cardPanel, let panel, let anchor = cardAnchor else { return }
        let visible = (NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main)?.visibleFrame ?? panel.frame
        let gap: CGFloat = 8
        var right = panel.frame.minX - gap
        if right - cardSize.width < visible.minX { right = visible.minX + cardSize.width }
        let x = right - cardSize.width
        var top = anchor.y + 10
        if top > visible.maxY { top = visible.maxY }
        var y = top - cardSize.height
        if y < visible.minY { y = visible.minY }
        cardPanel.setFrame(CGRect(x: x, y: y, width: cardSize.width, height: cardSize.height), display: false)
    }

    private func hideHoverCard() {
        cardHideWork?.cancel()
        cardHideWork = nil
        cardPanel?.orderOut(nil)
        cardRowId = nil
        cardAnchor = nil
    }

    /// The pointer left the row. Give it a moment to reach the card itself
    /// before closing it, and close it as soon as it leaves the card.
    private func tickHoverCard() {
        guard let cardPanel, cardPanel.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        if cardPanel.frame.contains(mouse) {
            cardHideWork?.cancel()
            cardHideWork = nil
            return
        }
        if let id = store.hoverCardId, store.row(id: id) != nil {
            cardHideWork?.cancel()
            cardHideWork = nil
            return
        }
        guard cardHideWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.hideHoverCard() }
        cardHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Measure the content, pin the window to exactly that size, and place it
    /// under the status item with the pointer aimed at the glyph.
    private func applyLayout() {
        guard let panel else { return }
        let layout = PanelLayoutEngine.layout(store: store, maxHeight: PanelMetrics.maxHeight)
        let anchor = statusAnchorRect()
        // Use the display that actually holds the status item. NSScreen.main
        // is only the screen with keyboard focus and may be the other display.
        let screen = targetScreen(for: anchor)
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1470, height: 923)
        let total = layout.panel + PanelMetrics.arrowHeight
        let placement = PanelPlacementMath.computePanelPlacement(anchor: anchor, visibleFrame: visible, panelWidth: PanelMetrics.width)
        // Publish the geometry rather than swapping the root view: a new root
        // view would rebuild the whole SwiftUI tree and cancel the hover
        // tracking that drives the floating detail card.
        if store.panelHeight != layout.panel { store.panelHeight = layout.panel }
        if store.listHeight != layout.list { store.listHeight = layout.list }
        if store.arrowX != placement.arrowX { store.arrowX = placement.arrowX }
        panel.setFrame(placement.windowFrame(height: total), display: true)
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    /// The screen that owns the status item, falling back to the screen that
    /// contains the status item's own window, and only then to the main screen.
    private func targetScreen(for anchor: CGRect) -> NSScreen? {
        let screens = NSScreen.screens
        if let screen = Self.screen(containing: anchor, in: screens) { return screen }
        if let window = item.button?.window, let screen = Self.screen(containing: window.frame, in: screens) { return screen }
        return NSScreen.main ?? screens.first
    }

    /// Which screen holds a rect. Coordinates are global, so negative x and y
    /// are normal on displays arranged left of or below the primary display.
    /// A screen is a hit when it contains the rect's centre; a rect straddling
    /// two screens goes to the one with the larger overlap.
    static func screen(containing rect: CGRect, in screens: [NSScreen]) -> NSScreen? {
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        if let match = screens.first(where: { $0.frame.contains(centre) }) { return match }
        var best: (screen: NSScreen, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(rect)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if best == nil || area > best!.area { best = (screen, area) }
        }
        return best?.screen
    }

    /// Write where the status item actually is, so the panel can be placed
    /// under the glyph instead of guessing from the screen edge.
    private func logAnchorDiagnostics() {
        var lines: [String] = []
        if let button = item.button {
            let inWindow = button.convert(button.bounds, to: nil)
            lines.append("button.window=\(String(describing: button.window?.frame))")
            lines.append("button.windowNil=\(button.window == nil)")
            lines.append("button.inWindow=\(inWindow)")
            if let window = button.window {
                lines.append("button.screen=\(window.convertToScreen(inWindow))")
            }
        }
        lines.append("anchor=\(statusAnchorRect())")
        lines.append("cgMenuBar=\(String(describing: menuBarWindowRect()))")
        lines.append("bundleID=\(String(describing: Bundle.main.bundleIdentifier))")
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] {
            for entry in list {
                let owner = entry[kCGWindowOwnerName as String] as? String ?? "-"
                let name = entry[kCGWindowName as String] as? String ?? "-"
                guard owner.lowercased().contains("codex") || name.lowercased().contains("codex") else { continue }
                lines.append("cg: owner=\(owner) name=\(name) bounds=\(String(describing: entry[kCGWindowBounds as String]))")
            }
        }
        try? lines.joined(separator: "\n").write(toFile: "/tmp/codex-monitor-anchor.log", atomically: true, encoding: .utf8)
    }

    /// Screen-space rect of the status item. Negative global x/y is normal on
    /// a display placed left of or below the primary display, so the only
    /// geometric sanity checks are: finite, non-empty, and inside the screen
    /// that hosts the item's own window.
    ///
    /// On some macOS builds the button lives in a window this process cannot
    /// see, so fall back to the CoreGraphics menu-bar window that carries our
    /// status item name, and finally to the menu bar end of the owning screen.
    private func statusAnchorRect() -> CGRect {
        let screens = NSScreen.screens
        if let button = item.button, let window = button.window {
            let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
            let hostWindowFrame = window.frame
            if let host = Self.screen(containing: hostWindowFrame, in: screens),
               Self.isSaneAnchorRect(rect), host.frame.contains(rect) {
                return rect
            }
        }
        if let rect = menuBarWindowRect(), Self.isSaneAnchorRect(rect),
           let host = Self.screen(containing: rect, in: screens), host.frame.contains(rect) {
            return rect
        }
        // Last resort: the right end of the menu bar on the screen that owns
        // the status item window (or the main screen when there is none).
        let host = item.button?.window.flatMap { Self.screen(containing: $0.frame, in: screens) }
            ?? NSScreen.main ?? screens.first
        let visible = host?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1470, height: 923)
        return CGRect(x: visible.maxX - 40, y: visible.maxY, width: 38, height: 30)
    }

    private static func isSaneAnchorRect(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite
            && rect.width > 4 && rect.height > 4
    }

    /// CoreGraphics reports windows in a top-left origin space anchored at the
    /// primary display's top-left, so a display to the left has negative X and
    /// a display above would have negative Y. Convert with the primary
    /// display's top edge (not the first screen's height, which is wrong when
    /// the primary display is not the first in the list), then require the
    /// result to sit in the menu bar of the screen that actually contains it.
    private func menuBarWindowRect() -> CGRect? {
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        var names: Set<String> = ["codex-monitor-primary", statusItemAutosaveName]
        if !bundleID.isEmpty {
            names.insert(bundleID)
            names.insert(bundleID + ".menu")
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let screens = NSScreen.screens
        let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
        let primaryTop = primary?.frame.maxY ?? 956
        var best: CGRect?
        for entry in list {
            guard let name = entry[kCGWindowName as String] as? String, names.contains(name) else { continue }
            guard let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double, let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double, let h = bounds["Height"] as? Double else { continue }
            let rect = CGRect(x: x, y: primaryTop - y - h, width: w, height: h)
            guard Self.isSaneAnchorRect(rect),
                  let host = Self.screen(containing: rect, in: screens),
                  host.frame.contains(rect),
                  rect.minY >= host.frame.maxY - 60 else { continue }
            if best == nil || rect.maxX > best!.maxX { best = rect }
        }
        return best
    }

    /// Close on a click anywhere else. The global monitor catches clicks in
    /// other apps, the local one covers our own windows.
    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.dismissIfOutside() }
        }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard let panel = self.panel, event.window === panel, panel.isKeyWindow else { return event }
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                let editor = panel.firstResponder as? NSTextView
                if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
                    if key == "f" {
                        self.store.beginSearch()
                        editor?.selectAll(nil)
                        return nil
                    }
                    // This accessory application has no Edit menu.
                    if self.store.searchVisible, let editor, editor.isFieldEditor {
                        switch key {
                        case "a": editor.selectAll(nil)
                        case "c": editor.copy(nil)
                        case "x": editor.cut(nil)
                        case "v": editor.paste(nil)
                        default: return event
                        }
                        return nil
                    }
                }
                if event.keyCode == 53, self.store.searchVisible, editor?.hasMarkedText() != true {
                    self.store.endSearch()
                    return nil
                }
                return event
            }
            if let window = event.window {
                let className = String(describing: type(of: window))
                if className.contains("Menu") { return event }
                if window === self.panelHost?.window { return event }
                if window === self.cardPanel { return event }
                if window === self.item.button?.window { return event }
            }
            self.hidePanel()
            return event
        }
    }

    private func dismissIfOutside() {
        guard let panel, panel.isVisible else { return }
        let location = NSEvent.mouseLocation
        if panel.frame.contains(location) { return }
        if cardPanel?.frame.contains(location) == true { return }
        if statusAnchorRect().contains(location) { return }
        hidePanel()
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor) }
        outsideClickMonitor = nil
        if let monitor = localEventMonitor { NSEvent.removeMonitor(monitor) }
        localEventMonitor = nil
    }

    private func captureIfNeeded() {
        guard let path = capturePath, let panelHost, let panel, panel.isVisible else { return }
        let live = store.live
        let status = store.connected ? "online" : "offline"
        let signature = status + "|" + String(store.feed?.delayed ?? 0) + "|" + live.map(\.id).joined(separator: ",") + "|" + String(store.expanded.sorted().joined(separator: ",")) + "|" + String(store.openHint ?? "")
        let height = panelHost.bounds.height
        guard !didCapture ? store.feed != nil : (signature != lastSignature || height != lastCapturedHeight) else { return }
        if height < 120 { return }
        panelHost.layoutSubtreeIfNeeded()
        let rep = panelHost.bitmapImageRepForCachingDisplay(in: panelHost.bounds)!
        rep.size = panelHost.bounds.size
        panelHost.cacheDisplay(in: panelHost.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
            lastSignature = signature
            lastCapturedHeight = height
            didCapture = true
        }
    }
    private var lastCapturedHeight: CGFloat = 0
}

#if !CODEX_MONITOR_PLACEMENT_TESTS
@main
struct MonitorApp {
    @MainActor private static var appDelegate: AppDelegate?

    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--version") { print("Codex Monitor Menu 1.0.0"); return }
        if arguments.contains("--snapshot") {
            let path = arguments.drop(while: { $0 != "--snapshot" }).dropFirst().first ?? "-"
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let row = try JSONDecoder().decode(TaskRow.self, from: data)
                print("id=" + row.id + " | " + row.presentation(now: row.last ?? 0).phase)
                exit(0)
            } catch { fputs("invalid fixture\n", stderr); exit(1) }
        }
        if arguments.contains("--probe") {
            let store = MonitorStore()
            let deadline = Date().addingTimeInterval(4)
            while (!store.connected && store.starting) || store.feed == nil {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
                if Date() >= deadline { break }
            }
            let p = store.presentation
            print("status=" + p.title + " | live=" + String(store.live.count) + " projects=" + String(store.feed?.projects?.count ?? 0))
            exit(store.connected ? 0 : 2)
        }
        if arguments.contains("--selftest") {
            runSelfTest()
            return
        }
        if arguments.contains("--render") || arguments.contains("--render-card") {
            let cardMode = arguments.contains("--render-card")
            let flag = cardMode ? "--render-card" : "--render"
            let path = arguments.drop(while: { $0 != flag }).dropFirst().first ?? "preview.png"
            let fixture = arguments.drop(while: { $0 != "--fixture" }).dropFirst().first
            let expandedArgument = arguments.drop(while: { $0 != "--expanded" }).dropFirst().first
            let expanded = Set((expandedArgument ?? "").split(separator: ",").map(String.init))
            let cardRow = arguments.drop(while: { $0 != "--card" }).dropFirst().first
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.finishLaunching()
            let render = PreviewRender(path: path, fixture: fixture, expanded: expanded, cardMode: cardMode, cardRowId: cardRow)
            render.render()
            exit(render.failed ? 1 : 0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        appDelegate = delegate
        app.delegate = delegate
        app.run()
    }
}
#endif

@MainActor private func runSelfTest() {
    func fixture(_ name: String) -> MonitorFeed {
        let url = URL(fileURLWithPath: "app/Tests/MonitorTests/fixtures/" + name + ".json")
        return try! JSONDecoder().decode(MonitorFeed.self, from: Data(contentsOf: url))
    }
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fputs("selftest failed: \(message)\n", stderr); exit(1) }
    }
    let sample = fixture("three-running")
    let store = MonitorStore.preview(sample)
    check(store.live.count == 3, "three live rows")
    check(store.shown.map(\.id).count == 3, "default shows all projects")
    store.selectProject("p-trigger")
    check(store.shown.map(\.id) == ["a2"], "official project id filters without relying on display name")
    store.selectProject("p-unknown")
    check(store.shown.isEmpty, "unknown project shows no unrelated work")
    store.toggleExpanded("a2")
    check(store.expanded == ["a2"], "toggle opens detail")
    store.toggleExpanded("a2")
    check(store.expanded.isEmpty, "toggle closes detail")
    let mixed = MonitorStore.preview(fixture("mixed"))
    check(mixed.live.count == 3, "quiet and unknown work remain visible")
    check(mixed.live.filter { $0.kind == .working || $0.kind == .finishing }.count == 2, "quiet is not counted as active work")
    let quietOnly = MonitorStore.preview(fixture("quiet"))
    check(quietOnly.presentation.tone == .quiet, "quiet work is surfaced when nothing else is active")
    let waiting = MonitorStore.preview(fixture("waiting"))
    check(waiting.presentation.tone == .waiting, "waiting for user outranks active work")
    let rec = MonitorStore.preview(fixture("recent-completed"))
    check(rec.recent.map(\.id) == ["c1", "c4", "c2", "c3"], "history includes older completions")
    check(rec.live.count == 2, "running rows unaffected by recent section")
    rec.selectProject("p-others")
    check(rec.recentShown.map(\.id) == ["c1", "c4", "c3"], "recent respects project filter")
    rec.selectProject("p-trigger")
    check(rec.recentShown.map(\.id) == ["c2"], "recent filter isolates project")
    // Use isolated preferences to exercise a restart without touching the user's flags.
    let suite = "MonitorHistoryTests." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    func historyFeed(day: Int, unread: Bool = true, running: Bool = false, manualUnread: Bool = false, completedDay: Int = 100) -> MonitorFeed {
        var rows = [[String: Any]]()
        for i in 0..<24 {
            var row: [String: Any] = ["id": String(i), "title": "Task", "project_id": i == 22 ? "other" : "demo",
                "unread": unread && (i < 4 || i == 23),
                "turns": [["status": "completed", "end": (completedDay - i) * 86400]]]
            if i == 22 { row["title"] = "GTA 标注同步" }
            if manualUnread && i == 10 { row["manual_unread"] = true }
            if running && i == 22 { row["last"] = day * 86400 }
            rows.append(row)
        }
        let data = try! JSONSerialization.data(withJSONObject: ["now": day * 86400, "rows": rows])
        return try! JSONDecoder().decode(MonitorFeed.self, from: data)
    }
    let search = MonitorStore.preview(historyFeed(day: 100))
    search.historyPage = 1
    search.beginSearch()
    search.searchText = "  gta 标注  "
    check(search.recentShown.map(\.id) == ["22"] && search.historyPages == 1, "search reaches page three")
    check(search.historyPage == 0 && search.unreadRows.isEmpty, "query resets page and counts")
    search.loadPreview(historyFeed(day: 100))
    check(search.searchText == "  gta 标注  " && search.recentShown.map(\.id) == ["22"], "refresh preserves search")
    search.beginSearch()
    search.toggleFlag("22")
    check(search.flaggedRows.map(\.id) == ["22"] && search.history.count == 1, "flag preserves matching row")
    search.searchText = "no such title"
    check(search.flaggedRows.isEmpty && search.history.isEmpty && search.recent.count == 24, "empty results preserve source")
    search.searchText = ""
    check(search.unreadRows.count == 4 && search.history.count == 24 && search.searchVisible, "clear keeps search open")
    search.endSearch()
    check(!search.searchVisible && search.historyPage == 1, "exit restores original page")
    search.beginSearch()
    search.searchText = "GTA"
    search.filter = "demo"
    check(search.history.isEmpty && search.flaggedRows.isEmpty, "project and search intersect")
    search.endSearch()
    check(search.historyPage == 0, "project change invalidates saved page")

    let byProject = MonitorStore.preview(fixture("recent-completed"))
    byProject.beginSearch()
    byProject.searchText = "ANALYTICS"
    check(byProject.shown.map(\.id) == ["a2"] && byProject.recentShown.map(\.id) == ["c2"], "case insensitive project search")
    check(byProject.live.count == 2 && byProject.recent.count == 4, "search leaves status counts alone")
    byProject.searchText = "Demo progress note"
    check(byProject.shown.isEmpty && byProject.history.isEmpty, "exclude body and progress text")
    byProject.endSearch()
    check(byProject.shown.count == 2 && byProject.history.count == 4, "exit clears query")

    let first = MonitorStore(autoRefresh: false, preferences: prefs)
    first.loadPreview(historyFeed(day: 100))
    check(first.unreadRows.count == 4 && first.history.count == 24, "initial unread window and cap")
    check(first.history.last?.id == "23", "old unread remains in history")
    check(first.look == .system && first.look.appearance == nil, "system appearance by default")
    first.look = .midnight
    check(first.recentShown.count == 8 && first.historyPages == 3, "history page size")
    first.historyPage = 2
    first.loadPreview(historyFeed(day: 100))
    check(first.recentShown.first?.id == "16" && first.recentShown.count == 8, "refresh keeps last page")
    for i in 0...8 { first.toggleFlag(String(i)) }
    check(first.historyPage == 2 && first.history.count == 24, "flagging keeps recent page stable")
    first.conversationTab = .flagged
    check(first.historyPage == 0 && first.historyPages == 2, "flagged tab starts at page one")
    first.historyPage = 1
    check(first.recentShown.map(\.id) == ["0"], "most recently flagged first")
    first.toggleFlag("0")
    check(first.historyPage == 0 && first.recentShown.count == 8, "last removal clamps page")
    for i in 1...8 { first.toggleFlag(String(i)) }
    first.toggleFlag("22")
    first.filter = "other"
    check(first.historyPage == 0 && first.flaggedRows.count == 1 && first.history.count == 1, "filter resets paging")
    let restored = MonitorStore(autoRefresh: false, preferences: UserDefaults(suiteName: suite))
    check(restored.look == .midnight && restored.look.appearance?.name == .darkAqua, "appearance survives restart")
    restored.loadPreview(historyFeed(day: 130))
    check(restored.unreadRows.count == 4 && restored.flaggedRows.first?.id == "22", "flags and unread survive restart")
    restored.loadPreview(historyFeed(day: 130, unread: false, running: true))
    check(restored.flaggedRows.isEmpty && restored.live.count == 1, "running task is shown only once")
    restored.loadPreview(historyFeed(day: 130, unread: false))
    check(restored.flaggedRows.map(\.id) == ["22"], "flag survives reopening")
    restored.toggleFlag("22")
    check(restored.flaggedRows.isEmpty && restored.history.count == 24, "unflag preserves history")
    let manualSuite = suite + ".manual"
    let manualPrefs = UserDefaults(suiteName: manualSuite)!
    defer { manualPrefs.removePersistentDomain(forName: manualSuite) }
    let manual = MonitorStore(autoRefresh: false, preferences: manualPrefs)
    manual.loadPreview(historyFeed(day: 130, unread: false, manualUnread: true))
    check(manual.unreadRows.map(\.id) == ["10"], "manual unread includes old conversation outside cutoff")
    manual.loadPreview(historyFeed(day: 130, unread: false, running: true, manualUnread: true))
    check(manual.unreadRows.map(\.id) == ["10"] && manual.live.map(\.id) == ["22"], "refresh keeps manual unread and running row")
    manual.toggleFlag("10")
    check(manual.unreadRows.map(\.id) == ["10"] && manual.flaggedRows.map(\.id) == ["10"] && manual.history.count == 23, "flag and manual unread coexist")
    manual.toggleFlag("10")
    check(manual.unreadRows.map(\.id) == ["10"] && manual.unreadRows.count == 1, "unflag keeps manual unread")
    manual.loadPreview(historyFeed(day: 130, unread: false))
    check(manual.unreadRows.isEmpty && manual.history.count == 24, "cleared manual receipt falls back to history")
    manual.loadPreview(historyFeed(day: 130, unread: true, manualUnread: false))
    check(manual.unreadRows.isEmpty && manual.history.count == 24, "ordinary unread still respects original cutoff")
    manualPrefs.synchronize()
    let advancedSuite = suite + ".advanced"
    let advancedPrefs = UserDefaults(suiteName: advancedSuite)!
    defer { advancedPrefs.removePersistentDomain(forName: advancedSuite) }
    advancedPrefs.set(130 * 86400.0, forKey: "unreadSince")
    let advanced = MonitorStore(autoRefresh: false, preferences: advancedPrefs)
    advanced.loadPreview(historyFeed(day: 131, unread: true, completedDay: 131))
    check(advanced.unreadRows.map(\.id) == ["0", "1"], "new ordinary unread enters fixed window after restart")
    advanced.loadPreview(historyFeed(day: 131, unread: false, manualUnread: true))
    check(advanced.unreadRows.map(\.id) == ["10"], "old manual unread bypasses fixed cutoff after restart")

    let regressMixedJSON = #"{"id":"m1","title":"mixed","turns":[{"status":"interrupted","start":100,"end":104,"duration":4},{"status":"completed","start":50,"end":94,"duration":44}]}"#
    let regressMixed = try! JSONDecoder().decode(TaskRow.self, from: Data(regressMixedJSON.utf8))
    check(regressMixed.completedTurn?.status == "completed", "trailing abort does not override a completion")
    check(regressMixed.completedTurn?.duration == 44, "uses completed turn duration not the abort")
    let regressSideJSON = #"{"id":"s1","title":"side","attached":true,"turns":[{"status":"completed","start":50,"end":94,"duration":44}]}"#
    let regressSide = try! JSONDecoder().decode(TaskRow.self, from: Data(regressSideJSON.utf8))
    check(regressSide.isSide, "attached rows flagged as side")
    check(MonitorRules.recentRows([regressSide], now: 200).map(\.id) == ["s1"], "side conversations included in recent")
    let tabs = MonitorStore.preview(fixture("side-tabs"))
    check(tabs.live.map(\.id) == ["active"], "closed tab cannot hide running work")
    check(tabs.unreadRows.isEmpty && tabs.recentShown.map(\.id) == ["open", "unknown"], "closed unread only in history")
    check(tabs.hasClosed, "short list can expand for hidden side tabs")
    tabs.includeClosed = true
    check(tabs.recentShown.map(\.id) == ["closed", "open", "unknown"], "chronological history")
    check(tabs.recentShown.first?.parentThreadId == "main" && tabs.recentShown.first?.displayProject == "dataworks", "parent metadata decoded")
    tabs.includeClosed = false
    tabs.toggleFlag("closed")
    check(tabs.flaggedRows.map(\.id) == ["closed"] && tabs.hasClosed, "hidden tab remains accessible in flagged")
    tabs.toggleFlag("closed")
    check(tabs.flaggedRows.isEmpty && tabs.hasClosed, "unflag returns closed tab to history")
    tabs.selectProject("dataworks")
    check(tabs.recentShown.isEmpty && tabs.hasClosed, "only a hidden tab in the parent project")
    tabs.includeClosed = true
    check(tabs.recentShown.first?.id == "closed", "recover closed tab under its displayed project")
    tabs.includeClosed = false
    tabs.beginSearch()
    tabs.searchText = "DATAWORKS"
    check(tabs.hasClosed && tabs.recentShown.isEmpty, "closed matches stay hidden")
    tabs.includeClosed = true
    check(tabs.recentShown.map(\.id) == ["closed"], "search uses the parent project of side conversations")
    // Existing flags lack timestamps. They stay accessible and follow new flags.
    prefs.set(["8", "3"], forKey: "followUpThreads")
    let order = MonitorStore(autoRefresh: false, preferences: prefs)
    order.loadPreview(historyFeed(day: 100, manualUnread: true))
    order.beginPanel()
    check(order.flaggedRows.map(\.id) == ["3", "8"], "legacy flags use completion order")
    let beforeRead = order.recentShown.map(\.id)
    check(beforeRead == ["0", "1", "2", "3", "10", "4", "5", "6"], "unread before read, regardless of flag")
    order.toggleFlag("10")
    check(order.recentShown.map(\.id) == beforeRead && order.unreadIDs.contains("10"), "flag leaves dot and position")
    order.recordOpen("10")
    order.loadPreview(historyFeed(day: 100))
    check(!order.unreadIDs.contains("10") && order.recentShown.map(\.id) == beforeRead, "receipt clears dot in place")
    order.conversationTab = .unread
    check(order.recentShown.map(\.id) == ["0", "1", "2", "3"], "unread only including flagged")
    order.conversationTab = .flagged
    check(order.recentShown.map(\.id) == ["10", "3", "8"], "new flag before legacy flags")
    order.endPanel()
    order.beginPanel()
    check(order.conversationTab == .recent && order.recentShown.map(\.id) == beforeRead, "opened conversation follows remaining unread")
    order.loadPreview(historyFeed(day: 100, unread: false))
    check(order.recentShown.map(\.id) == beforeRead && order.unreadRows.isEmpty, "read receipts keep rows stable")
    order.endPanel()
    let reopened = MonitorStore(autoRefresh: false, preferences: prefs)
    reopened.loadPreview(historyFeed(day: 100, unread: false))
    check(reopened.history.first?.id == "10" && reopened.flaggedRows.first?.id == "10", "opens and flags persist independently")
    check(reopened.history.first?.completedEnd == 90 * 86400, "opening does not change completion time")
    print("selftest passed: conversation tabs, read receipts, flags, recency, paging, search, projects and side conversations")
    exit(0)
}
