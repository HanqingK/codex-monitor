import SwiftUI
import AppKit
import MonitorCore

// The desktop panel borrows the calm of a native macOS popover and the scanability
// of a menu-bar utility. Every state is carried by type, weight, and one accent.

enum Palette {
    static let primary = tint(0x152739, 0xF4F4FA)
    static let secondary = tint(0x52667A, 0xBCC1D0)
    static let tertiary = secondary
    static let stroke = primary.opacity(0.10)
    static let hover = primary.opacity(0.05)
    static let live = tint(0x1862B3, 0xADA2FF)
    static let blue = live
    static let amber = tint(0x39567A, 0xFFBE87)
    static let neutral = secondary
    static let success = tint(0x1F8F61, 0x55D49A)
    static let paper = tint(0xF8FBFF, 0x282A35)
    static let top = tint(0xDFEDFF, 0x222038)
    static let bottom = tint(0xEEF3FA, 0x161820)
    static let failure = tint(0xB73830, 0xFF998F)

    // Resolve mist and midnight colors against the window's current appearance.
    private static func tint(_ mist: Int, _ midnight: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? midnight : mist
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

enum PanelMetrics {
    static let width: CGFloat = 430
    static let maxHeight: CGFloat = 720
    static let headerHeight: CGFloat = 42
    static let filterHeight: CGFloat = 34
    static let searchHeight: CGFloat = 38
    static let recentHeaderHeight: CGFloat = 28
    static let sectionSpacing: CGFloat = 14
    static let groupRadius: CGFloat = 10
    static let footerHeight: CGFloat = 32
    static let noticeHeight: CGFloat = 30
    static let arrowHeight: CGFloat = 9
    static let cornerRadius: CGFloat = 12
    static func chromeHeight(searchVisible: Bool) -> CGFloat {
        headerHeight + filterHeight + footerHeight + 3 + (searchVisible ? searchHeight : 0)
    }
}

/// The panel is non-activating. Request its field editor after the field
/// actually joins the window, and only on explicit Find or Clear actions.
private struct PanelSearchField: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int

    final class Field: NSTextField {
        var lastRequest: Int?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { focusAfterLayout() }
        }

        func focusAfterLayout() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.isVisible else { return }
                window.makeKey()
                window.makeFirstResponder(self)
                self.currentEditor()?.selectAll(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "搜索对话标题或项目"
        field.setAccessibilityLabel("搜索对话标题或项目")
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = .systemFont(ofSize: 12)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let composing = (field.currentEditor() as? NSTextView)?.hasMarkedText() == true
        if field.stringValue != text && (!composing || field.lastRequest != focusRequest) {
            field.stringValue = text
        }
        if field.lastRequest != focusRequest {
            field.lastRequest = focusRequest
            if field.window != nil { field.focusAfterLayout() }
        }
    }
}

struct DesktopPanel: View {
    @ObservedObject var store: MonitorStore
    let close: () -> Void
    /// Measuring mode drops every height constraint so the content can report
    /// its natural size; the live panel is then pinned to exact numbers.
    let measuring: Bool
    let panelHeight: CGFloat
    let listHeight: CGFloat

    init(store: MonitorStore, close: @escaping () -> Void, measuring: Bool = false, panelHeight: CGFloat = 0, listHeight: CGFloat = 0) {
        self.store = store
        self.close = close
        self.measuring = measuring
        self.panelHeight = panelHeight
        self.listHeight = listHeight
    }

    private var fixedHeight: CGFloat? { measuring ? nil : panelHeight }

    private var accountSectionHeight: CGFloat {
        AccountQuotaCard.height(for: store.account)
    }

    /// Chrome that is on screen right now (notice included or not). The list must
    /// take whatever is left of the pinned panel height, otherwise the rigid
    /// header and footer get centred (top band) or pushed out (clipped footer)
    /// whenever the window and the rendered content disagree by a few points.
    private var liveChromeHeight: CGFloat {
        PanelMetrics.chromeHeight(searchVisible: store.searchVisible) + (showsOfflineNotice ? PanelMetrics.noticeHeight : 0) + accountSectionHeight
    }

    private var liveListHeight: CGFloat {
        max(0, panelHeight - liveChromeHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(Palette.stroke).frame(height: 1)
            accountCard
            Rectangle().fill(Palette.stroke).frame(height: 1)
            if showsOfflineNotice { offlineNotice }
            content
            Rectangle().fill(Palette.stroke).frame(height: 1)
            bottomBar
        }
        .frame(width: PanelMetrics.width)
        .frame(height: fixedHeight, alignment: .top)
        .clipped()
        .onAppear { store.refresh() }
    }

    private var showsOfflineNotice: Bool { store.showsOfflineNotice }

    // MARK: Header & footer

    private var topBar: some View {
        HStack(spacing: 9) {
            Image(nsImage: BrandGlyph.titleImage())
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 16)
                .foregroundStyle(Palette.live)
                .accessibilityHidden(true)
            Text("Codex Monitor")
                .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.primary)
            Spacer()
            Button(action: { store.refresh() }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .help("刷新任务 · 每 3 秒自动同步")
            .accessibilityLabel("立即刷新任务")
            Menu {
                Menu("外观") {
                    Picker("外观", selection: $store.look) {
                        ForEach(PanelAppearance.allCases, id: \.self) { look in
                            Text(look.title).tag(look)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Divider()
                Button("刷新", systemImage: "arrow.clockwise") { store.refresh(); store.refreshAccountNow() }
                Divider()
                Button("打开 Codex", systemImage: "arrow.up.forward.app", action: store.openCodex)
                Divider()
                Button("退出 Codex Monitor", systemImage: "power", role: .destructive, action: close)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多")
            .accessibilityLabel("更多")
        }
        .padding(.horizontal, 16)
        .frame(height: PanelMetrics.headerHeight)
    }

    private var bottomBar: some View {
        HStack(spacing: 6) {
            Circle().fill(store.connected ? Palette.live : Palette.amber).frame(width: 5, height: 5)
            if let hint = store.openHint {
                Text(hint).foregroundStyle(Palette.primary)
            } else {
                Text(store.connected ? "本机只读 · 每 3 秒同步" : (store.feed == nil ? "正在连接本机服务" : "连接中断 · 保留上次快照"))
            }
            Spacer()
            Button("打开 Codex", action: store.openCodex)
                .buttonStyle(.plain)
                .foregroundStyle(Palette.secondary)
                .help("打开 Codex 应用")
        }
        .font(.system(size: 11, weight: .regular))
        .padding(.horizontal, 16)
        .frame(height: PanelMetrics.footerHeight)
    }

    private var offlineNotice: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
            Text(store.connected ? "数据更新延迟，以下可能不是最新状态" : "连接中断，以下快照仅供参考；计时暂停刷新。")
            Spacer()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.amber)
        .padding(.horizontal, 16)
        .frame(height: PanelMetrics.noticeHeight)
        .background(Palette.amber.opacity(0.075))
    }

    // MARK: Main ChatGPT account

    /// Display the quota reported by Codex for this login. No local percentage
    /// threshold is presented as an account restriction: only the backend's
    /// explicit limit signal changes the usage wording and color.
    private var accountCard: some View {
        AccountQuotaCard(account: store.account, now: store.displayNow,
                         loadingHint: store.connected ? nil : "等待本机服务",
                         offline: store.account != nil && !store.connected,
                         canRefresh: !store.freezePreview, refresh: { store.refreshAccountNow() })
            .frame(height: accountSectionHeight, alignment: .top)
    }

    // MARK: Running feed

    @ViewBuilder private var content: some View {
        if store.feed == nil && !store.connected {
            statusPlaceholder(symbol: "wifi.exclamationmark", title: "正在连接本机服务", subtitle: "连接后自动显示活跃对话，无需刷新。")
        } else if !store.searchVisible && store.live.isEmpty && store.recent.isEmpty {
            statusPlaceholder(symbol: store.connected ? "checkmark.circle" : "wifi.exclamationmark", title: store.connected ? "当前没有运行任务" : "连接中断", subtitle: store.connected ? "开始对话后，进度会自动出现在这里。" : "正在重试本机只读服务。")
        } else {
            feed
        }
    }

    private func statusPlaceholder(symbol: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 25, weight: .light))
                .foregroundStyle(Palette.tertiary)
            Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Palette.primary)
            Text(subtitle).font(.system(size: 11)).foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 32)
    }

    private var feed: some View {
        VStack(spacing: 0) {
            projectPicker
            if store.searchVisible { searchBar }
            Rectangle().fill(Palette.stroke).frame(height: 1)
            if measuring {
                measuredRows
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) { rowContent }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
                .frame(height: liveListHeight)
            }
        }
    }

    private var measuredRows: some View {
        VStack(spacing: 0) { rowContent }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
    }

    @ViewBuilder private var rowContent: some View {
        let rows = store.shown
        if !rows.isEmpty {
            runningHeader(count: rows.count)
            SectionGroup(tone: .running) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    TaskRowView(row: row, now: store.displayNow, opening: store.openingId == row.id, expanded: store.expanded.contains(row.id), density: .dense, toggleExpanded: { store.toggleExpanded(row.id) }, open: { store.open(row) }, hoverChanged: { store.setHover(row.id, inside: $0) }, query: store.searchQuery)
                    if index < rows.count - 1 { sectionDivider }
                }
            }
            .padding(.bottom, PanelMetrics.sectionSpacing)
        }
        if !store.recent.isEmpty || rows.isEmpty {
            conversationHeader
            SectionGroup(tone: .history) {
                if store.visibleHistory.isEmpty {
                    Text(emptyMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                } else {
                    historyRows(store.recentShown)
                }
            }
        }
    }

    private var emptyMessage: String {
        switch store.conversationTab {
        case .unread: return store.searchQuery.isEmpty ? "没有未读会话" : "没有匹配的未读会话"
        case .flagged: return store.searchQuery.isEmpty ? "点击会话右侧的旗标，留到以后查看。" : "没有匹配的已标记会话"
        case .recent:
            if store.hasClosed { return "勾选「含已关闭」查看已关闭的侧边对话。" }
            return store.searchQuery.isEmpty ? "暂无最近会话" : "没有找到匹配的对话，试试其他关键词或项目。"
        }
    }

    private var conversationHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                conversationTabs
                Spacer(minLength: 0)
                conversationControls
            }
            VStack(alignment: .leading, spacing: 2) {
                conversationTabs
                HStack { Spacer(); conversationControls }
            }
        }
        .padding(.bottom, 6)
    }

    private var conversationTabs: some View {
        HStack(spacing: 4) {
            ForEach(ConversationTab.allCases, id: \.self) { tab in
                let selected = store.conversationTab == tab
                Button {
                    store.conversationTab = tab
                } label: {
                    HStack(spacing: 4) {
                        if tab == .flagged {
                            Image(systemName: "flag.fill").font(.system(size: 10))
                        }
                        Text(tab.rawValue)
                        if tab != .recent {
                            Text(String(tab == .unread ? store.unreadRows.count : store.flaggedRows.count))
                                .monospacedDigit()
                        }
                    }
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Palette.live : Palette.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: PanelMetrics.recentHeaderHeight)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottom) {
                        if selected { Capsule().fill(Palette.live).frame(height: 2) }
                    }
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    @ViewBuilder private var conversationControls: some View {
        if store.conversationTab == .recent && store.hasClosed {
            Toggle("含已关闭", isOn: $store.includeClosed)
                .toggleStyle(.checkbox).controlSize(.small)
                .fixedSize().help("包含已关闭的侧边对话")
        }
        pager($store.historyPage, pages: store.historyPages, title: store.conversationTab.rawValue)
    }

    private func historyRows(_ rows: [TaskRow]) -> some View {
        ForEach(rows) { row in
            CompletedRowView(row: row, now: store.displayNow, opening: store.openingId == row.id,
                             flagged: store.flagged.contains(row.id), unread: store.unreadIDs.contains(row.id),
                             toggleFlag: { store.toggleFlag(row.id) }, open: { store.open(row) },
                             hoverChanged: { store.setHover(row.id, inside: $0) }, query: store.searchQuery)
            if row.id != rows.last?.id {
                sectionDivider
            }
        }
    }

    private var sectionDivider: some View {
        Rectangle().fill(Palette.stroke).frame(height: 1).padding(.horizontal, 6)
    }

    private func runningHeader(count: Int) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "play.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.live)
                .frame(width: 17)
            Text("运行中")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.primary.opacity(0.88))
            Spacer()
            Text("\(count) 条")
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 7)
        .frame(height: PanelMetrics.recentHeaderHeight)
        .padding(.bottom, 4)
    }

    @ViewBuilder private func pager(_ page: Binding<Int>, pages: Int, title: String) -> some View {
        if pages > 1 {
            HStack(spacing: 2) {
                Button { page.wrappedValue = max(0, page.wrappedValue - 1) } label: {
                    Image(systemName: "chevron.left").frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .disabled(page.wrappedValue == 0)
                .accessibilityLabel(title + "上一页")
                Text("\(page.wrappedValue + 1) / \(pages)").monospacedDigit()
                Button { page.wrappedValue = min(pages - 1, page.wrappedValue + 1) } label: {
                    Image(systemName: "chevron.right").frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .disabled(page.wrappedValue >= pages - 1)
                .accessibilityLabel(title + "下一页")
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Palette.secondary)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
            if measuring {
                Spacer()
            } else {
                PanelSearchField(text: $store.searchText, focusRequest: store.searchFocusRequest)
                    .frame(maxWidth: .infinity)
            }
            if !store.searchText.isEmpty {
                Button {
                    store.searchText = ""
                    store.beginSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
                .help("清除搜索")
            }
            Button("取消") { store.endSearch() }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.live)
                .help("退出搜索 (Esc)")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Palette.paper))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.live.opacity(0.45)))
        .padding(.horizontal, 14)
        .frame(height: PanelMetrics.searchHeight, alignment: .top)
    }

    private var projectPicker: some View {
        let all = store.feed?.projects ?? []
        let working = store.live.filter { $0.kind == .working || $0.kind == .finishing }.count
        let waiting = store.live.filter { $0.kind == .waitingForYou }.count
        let quiet = store.live.filter { $0.kind == .quiet || $0.kind == .other }.count
        return HStack(spacing: 11) {
            summaryDot(count: working, color: Palette.live, label: "运行中")
            if waiting > 0 { summaryDot(count: waiting, color: Palette.amber, label: "等待你", accessibleLabel: "待你处理") }
            if quiet > 0 { summaryDot(count: quiet, color: Palette.neutral, label: "待核实", accessibleLabel: "待核实") }
            Spacer(minLength: 4)
            Button {
                if store.searchVisible { store.endSearch() } else { store.beginSearch() }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(store.searchVisible ? Palette.live : Palette.secondary)
                    .frame(width: 24, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .help("搜索对话标题或项目 (⌘F)")
            .accessibilityLabel(store.searchVisible ? "退出搜索" : "搜索对话标题或项目")
            Menu {
                Button { store.filter = ProjectFilter.all } label: { filterOption("全部项目", ProjectFilter.all) }
                Divider()
                ForEach(all) { project in
                    Button { store.filter = project.id } label: { filterOption(project.name, project.id) }
                }
                let none = MonitorRules.filtered(store.live + store.recent, projectId: ProjectFilter.none).count
                if none > 0 {
                    Divider()
                    Button { store.filter = ProjectFilter.none } label: { filterOption("未归入项目", ProjectFilter.none) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 9.5, weight: .medium))
                    Text(filterName).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold)).foregroundStyle(Palette.secondary)
                }
                .foregroundStyle(Palette.primary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("项目筛选 · " + filterName)
        }
        .padding(.horizontal, 16)
        .frame(height: PanelMetrics.filterHeight)
    }

    private func summaryDot(count: Int, color: Color, label: String, accessibleLabel: String? = nil) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(String(count)).font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
            Text(label).font(.system(size: 11, weight: .regular)).foregroundStyle(Palette.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(count) + " 个任务" + (accessibleLabel ?? label))
    }

    private func filterOption(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(String(MonitorRules.filtered(store.live, projectId: value).count))
        }
    }

    private var filterName: String {
        if store.filter == ProjectFilter.all { return "全部项目" }
        if store.filter == ProjectFilter.none { return "未归入项目" }
        return store.feed?.projects?.first(where: { $0.id == store.filter })?.name ?? "全部项目"
    }
}

enum SectionTone {
    case running, history

    var accent: Color {
        switch self {
        case .running: return Palette.live
        case .history: return Palette.success
        }
    }
}

struct AccountQuotaCard: View {
    let account: AccountSnapshot?
    let now: Double
    let loadingHint: String?
    var offline: Bool = false
    var canRefresh: Bool = false
    var refresh: () -> Void = {}

    static func height(for account: AccountSnapshot?) -> CGFloat {
        guard let account, account.isReady else { return 66 }
        return 40 + CGFloat(account.quota?.windows.count ?? 0) * 22
    }

    private var usageBlue: Color { Palette.live }
    private var usageAmber: Color { Palette.amber }
    private var usageRed: Color { Palette.failure }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let account, account.isReady, let identity = account.account, let limits = account.quota {
                let stale = account.isStale || offline
                header(identity, stale: stale, limited: limits.limited == true, refreshing: account.isRefreshing)
                ForEach(Array(limits.windows.enumerated()), id: \.offset) { _, window in
                    row(window, limited: limits.limited == true, stale: stale)
                }
            } else {
                message
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("ChatGPT 主账号")
    }

    private var refreshButton: some View {
        Button(action: refresh) {
            if account?.isRefreshing == true {
                ProgressView().controlSize(.mini).frame(width: 20, height: 20)
            } else {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!canRefresh || account?.isRefreshing == true)
        .help("刷新主账号额度")
        .accessibilityLabel("刷新主账号额度")
    }

    private func header(_ identity: AccountIdentity, stale: Bool, limited: Bool, refreshing: Bool) -> some View {
        HStack(alignment: .center, spacing: 7) {
            Text(identity.email)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Palette.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if stale {
                Text("上次数据")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(usageAmber)
                    .help(account?.message ?? "上次成功读取，刷新后将更新")
            }
            if limited {
                Text("额度受限")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(usageRed)
            }
            if let plan = AccountRules.planName(identity.plan) {
                Text(plan)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
            }
            refreshButton
        }
        .frame(height: 20)
    }

    private func remainingColor(_ level: QuotaRemainingLevel) -> Color {
        switch level {
        case .high: return usageBlue
        case .medium: return usageAmber
        case .low: return usageRed
        }
    }

    private func row(_ window: AccountQuotaWindow, limited: Bool, stale: Bool) -> some View {
        let remaining = window.remainingPercent
        let level = AccountRules.remainingLevel(remaining)
        return HStack(spacing: 7) {
            Text(window.title)
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
                .frame(width: 78, alignment: .leading)
            Text("剩 \(remaining)%")
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Palette.primary)
                .frame(width: 50, alignment: .trailing)
            UsageProgressBar(percent: Double(remaining), color: remainingColor(level), stale: stale)
                .frame(height: 5)
            Text(AccountRules.resetRemaining(resetsAt: window.resetsAt, now: now, stale: stale))
                .font(.system(size: 10.5, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(Palette.secondary)
                .frame(width: 57, alignment: .trailing)
                .help(AccountRules.resetDateText(window.resetsAt))
        }
        .frame(height: 22)
        .help(window.title + " · " + AccountRules.remainingCaption(percent: remaining, limited: limited) + (stale ? " · 上次成功读取，可能已过期" : "") + " · " + AccountRules.resetDateText(window.resetsAt))
    }

    @ViewBuilder private var message: some View {
        if let account {
            if account.state == "signed_out" || account.state == "api_key" {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("ChatGPT 主账号").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.primary)
                        Spacer(minLength: 4)
                        refreshButton
                    }
                    Text(account.message ?? "当前账号不提供套餐额度").font(.system(size: 10.5)).foregroundStyle(Palette.secondary).lineLimit(2)
                }
            } else {
                HStack(alignment: .center, spacing: 5) {
                    Image(systemName: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(usageAmber)
                    Text(account.message ?? "暂时无法读取主账号额度").font(.system(size: 10.5)).foregroundStyle(Palette.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    refreshButton
                }
                .help(account.message ?? "")
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle").font(.system(size: 11)).foregroundStyle(Palette.secondary)
                Text(loadingHint ?? "正在读取 ChatGPT 主账号额度…").font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
                Spacer(minLength: 4)
                refreshButton
            }
        }
    }
}

struct UsageProgressBar: View {
    let percent: Double
    let color: Color
    let stale: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.stroke)
                Capsule().fill(color.opacity(stale ? 0.40 : 0.90))
                    .frame(width: max(0, geo.size.width * percent / 100))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("剩余 \(Int(percent))%")
    }
}

struct SectionGroup<Content: View>: View {
    let tone: SectionTone
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.groupRadius, style: .continuous)
        VStack(spacing: 0, content: content)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape.fill(Color.primary.opacity(0.032))
            )
            .overlay(
                shape.stroke(tone.accent.opacity(0.15), lineWidth: 1)
            )
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

// MARK: Task row

private func highlighted(_ value: String, query: String) -> Text {
    guard !query.isEmpty else { return Text(value) }
    var result = AttributedString(value)
    var start = result.startIndex
    while start < result.endIndex,
          let match = result[start...].range(of: query, options: .caseInsensitive, locale: .current),
          match.upperBound > start {
        result[match].backgroundColor = Color.yellow.opacity(0.42)
        start = match.upperBound
    }
    return Text(result)
}

enum TaskRowDensity { case dense, comfortable }

struct SideBadge: View {
    var closed = false
    var body: some View {
        HStack(spacing: 2.5) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 7.5, weight: .semibold))
            Text("侧边")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(Palette.blue)
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Palette.blue.opacity(0.10)))
        .fixedSize()
        .help("侧边对话 · 从主对话分出")
        if closed {
            Text("已关闭")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Palette.secondary)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Palette.hover))
                .fixedSize()
                .help("主对话中已没有这个侧边标签页")
        }
    }
}

struct TaskRowView: View {
    let row: TaskRow
    let now: Double
    let opening: Bool
    let expanded: Bool
    let density: TaskRowDensity
    let toggleExpanded: () -> Void
    let open: () -> Void
    let hoverChanged: (Bool) -> Void
    let query: String
    @State private var hovering = false

    private var model: TaskPresentation { row.presentation(now: now) }
    private var accent: Color { RowStyle.accent(model) }

    var body: some View {
        let model = self.model
        Group {
            if density == .dense { denseBody(model) } else { comfortableBody(model) }
        }
        .padding(.vertical, density == .dense ? 7.5 : 12)
        .padding(.horizontal, density == .dense ? 6 : 8)
        .background(RoundedRectangle(cornerRadius: density == .dense ? 7 : 8, style: .continuous).fill(hovering ? Palette.hover : Color.clear))
        .padding(.horizontal, density == .dense ? -6 : -8)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            hoverChanged(inside)
        }
        .onTapGesture(perform: open)
        .help(row.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(model))
        .accessibilityAction(named: "展开详情", toggleExpanded)
        .accessibilityAction(named: "在 Codex 打开", open)
    }

    /// Three compact lines fit eight usual tasks at once: the identity and
    /// title share the first line, live phase and its timer the second, and
    /// elapsed / expected finish the third. Controls reveal on hover or focus.
    private func denseBody(_ model: TaskPresentation) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if row.isSubtask { subtaskBadge }
                if row.isSide { SideBadge() }
                highlighted(row.title, query: query)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                highlighted(row.displayProject, query: query).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                if hovering || expanded { controls(compact: true) }
            }
            densePhase
            denseTiming
            if expanded { details }
        }
    }

    private func comfortableBody(_ model: TaskPresentation) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            title
            phase
            timing
            if expanded { details }
        }
    }

    private var densePhase: some View {
        HStack(spacing: 5) {
            Image(systemName: icon(for: model))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 12)
            Text(row.phaseSummary(now: now))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.primary.opacity(0.88))
                .lineLimit(1)
            Text(MonitorRules.compactDuration(row.phaseElapsed(now: now)))
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(accent)
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
    }

    private var denseTiming: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 9, weight: .regular)).foregroundStyle(Palette.tertiary)
                Text("已运行 " + MonitorRules.compactDuration(row.elapsed(now: now))).foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 8)
            if let summary = row.etaSummary(now: now) {
                HStack(spacing: 4) {
                    Text("预计").foregroundStyle(Palette.secondary)
                    Text(summary).foregroundStyle(Palette.primary.opacity(0.82))
                }
                .help("历史" + (row.eta?.same == true ? "同项目" : "跨项目") + " " + String(row.eta?.n ?? 0) + " 条 · 中位估计与中间 50% 区间，仅供参考")
            } else {
                Text(row.kind == .waitingForYou ? "等待处理" : row.kind == .quiet ? "暂不估算" : row.kind == .finishing ? "正在收尾" : "暂不估算")
                    .foregroundStyle(Palette.secondary)
            }
        }
        .font(.system(size: 11, weight: .regular))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.top, 3.5)
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 1 : 0) {
            Button(action: toggleExpanded) {
                HStack(spacing: 3) {
                    if !compact { Text(expanded ? "收起" : "详情").font(.system(size: 11, weight: .regular)) }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(Palette.secondary)
                .frame(minWidth: 20, minHeight: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .help(expanded ? "收起任务详情" : "查看开始时间、阶段依据和预计区间")
            .accessibilityLabel((expanded ? "收起" : "展开") + "任务详情")
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if row.canOpenInCodex {
                Button(action: open) {
                    HStack(spacing: 3) {
                        if opening { ProgressView().controlSize(.mini).frame(width: 9, height: 9) }
                        Text(opening ? "打开中" : "打开").font(.system(size: 11, weight: .medium))
                        Image(systemName: "arrow.up.forward").font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(Palette.primary.opacity(0.80))
                    .padding(.horizontal, 5)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.hover))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(opening)
                .help("在官方 Codex 打开这条对话")
                .accessibilityLabel("在 Codex 打开 " + row.title)
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 6) {
            Circle().fill(accent).frame(width: 6, height: 6)
            highlighted(row.displayProject, query: query)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
            if row.isSubtask { subtaskBadge }
            if row.isSide { SideBadge() }
            Spacer(minLength: 8)
            controls(compact: false)
        }
    }

    private var subtaskBadge: some View {
        Text("子任务")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Palette.hover))
            .fixedSize()
    }

    private var title: some View {
        highlighted(row.title, query: query)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Palette.primary)
            .lineLimit(expanded ? 4 : 1)
            .truncationMode(.tail)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var phase: some View {
        HStack(spacing: 5) {
            Image(systemName: icon(for: model))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(accent)
                .frame(width: 13)
            Text(row.phaseSummary(now: now))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.primary.opacity(0.88))
                .lineLimit(1)
            Text(MonitorRules.compactDuration(row.phaseElapsed(now: now)))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(accent)
            Spacer(minLength: 0)
        }
        .padding(.top, 6)
    }

    private func icon(for model: TaskPresentation) -> String { RowStyle.icon(model, row) }

    private var timing: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 10, weight: .regular)).foregroundStyle(Palette.tertiary)
                Text("已运行 " + MonitorRules.compactDuration(row.elapsed(now: now)))
                    .foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 8)
            if let summary = row.etaSummary(now: now) {
                HStack(spacing: 4) {
                    Text("预计").foregroundStyle(Palette.secondary)
                    Text(summary).foregroundStyle(Palette.primary.opacity(0.82))
                }
                .help("历史" + (row.eta?.same == true ? "同项目" : "跨项目") + " " + String(row.eta?.n ?? 0) + " 条 · 中位估计与中间 50% 区间，仅供参考")
            } else {
                Text(row.kind == .waitingForYou ? "等待处理" : row.kind == .quiet ? "暂不估算" : row.kind == .finishing ? "正在收尾" : "暂不估算")
                    .foregroundStyle(Palette.secondary)
            }
        }
        .font(.system(size: 11, weight: .regular))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.top, 6)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Palette.stroke).frame(height: 1).padding(.vertical, 4)
            detailLine("阶段说明", model.detail)
            if let operation = row.operation, let name = operation.name?.nonempty {
                detailLine("当前调用", name + (operation.target?.nonempty.map { " · " + $0 } ?? ""))
            }
            if let start = row.startTime { detailLine("开始时间", startText(start)) }
            if let stageHint = row.stage?.hint?.nonempty { detailLine("计时口径", stageHint) }
            if let eta = row.eta, let range = row.etaRange(now: now) {
                detailLine("预估依据", (eta.same ? "同项目" : "跨项目") + " " + String(eta.n) + " 个已完成轮次 · 结束区间 " + MonitorRules.timeRange(range) + " · 仅供参考")
            }
            if let note = row.displayNote { detailLine("最近进度", note) }
            if let model = row.model?.nonempty {
                let short = model.split(separator: "/").last.map(String.init) ?? model
                detailLine("模型", short + (row.effort?.nonempty.map { " · " + $0 } ?? ""))
            }
        }
        .padding(.top, 2)
        .onTapGesture {} // selecting detail text should not launch Codex
        .accessibilityElement(children: .combine)
    }

    private func detailLine(_ label: String, _ value: String) -> some View { DetailLine(label: label, value: value) }

    private func startText(_ start: Double) -> String { RowStyle.startText(start) }

    private func accessibilityText(_ model: TaskPresentation) -> String {
        var values = [model.heading + "，" + row.title, row.phaseSummary(now: now) + "，当前阶段 " + MonitorRules.compactDuration(row.phaseElapsed(now: now)), "已运行 " + MonitorRules.compactDuration(row.elapsed(now: now))]
        if let summary = row.etaSummary(now: now) { values.append("预计还需 " + summary + "，仅供参考") } else { values.append("暂不估算剩余时间") }
        values.append(model.detail)
        return values.joined(separator: "。")
    }
}

// MARK: Completed row

/// A two-line row shared by all conversation tabs.
/// Identity and title on top, completion recency and duration below, with the
/// jump action revealed on hover just like a live row. Split into small
/// sub-views so the SwiftUI type-checker stays fast.
struct CompletedRowView: View {
    let row: TaskRow
    let now: Double
    let opening: Bool
    let flagged: Bool
    let unread: Bool
    let toggleFlag: () -> Void
    let open: () -> Void
    let hoverChanged: (Bool) -> Void
    let query: String
    @State private var hovering = false

    private var status: String? { row.completedTurn?.status }
    private var accent: Color { RowStyle.completedAccent(status) }
    private var ago: String { RowStyle.completionTime(row, now: now) }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 0) {
                    identityLine
                    metaLine
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在 Codex 打开 " + row.title)
            .accessibilityLabel((unread ? "未读，" : "") + accessibilityText)
            Button(action: toggleFlag) {
                Image(systemName: flagged ? "flag.fill" : "flag")
                    .font(.system(size: 12))
                    .foregroundStyle(flagged ? Palette.amber : Palette.secondary)
                    .frame(width: 26, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(flagged || hovering ? 1 : 0)
            .help(flagged ? "取消标记" : "标记会话")
            .accessibilityLabel(flagged ? "取消标记" : "标记会话")
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(rowBackground)
        .padding(.horizontal, -6)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            hoverChanged(inside)
        }
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(hovering ? Palette.hover : Color.clear)
    }

    private var accessibilityText: String {
        (row.isSide ? "侧边对话，标签" + row.sideTabLabel + "，" : "") + row.displayProject + "，" + row.title + "，" + MonitorRules.outcomeText(status) + "，" + ago + "完成"
    }

    private var identityLine: some View {
        HStack(spacing: 6) {
            if unread { Circle().fill(Palette.blue).frame(width: 6, height: 6) }
            if row.isSide { SideBadge(closed: row.sideTabClosed) }
            highlighted(row.title, query: query)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if opening { ProgressView().controlSize(.mini) }
            else if hovering { Image(systemName: "arrow.up.forward").font(.caption) }
        }
    }

    private var metaLine: some View {
        HStack(spacing: 5) {
            (highlighted(row.displayProject, query: query) + Text(" ·")).font(.system(size: 11, weight: .medium)).lineLimit(1).foregroundStyle(Palette.secondary)
            Text(ago + "完成")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(Palette.secondary)
            if let d = row.completedTurn?.duration, d > 0 {
                Text("· 耗时 " + MonitorRules.compactDuration(d))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 8)
            if status != "completed" {
                Text(MonitorRules.outcomeText(status))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(accent)
            }
        }
        .padding(.top, 3.5)
    }
}

// MARK: Hover card

/// Row formatting shared by the inline detail block and the floating card, so
/// the two cannot drift apart.
enum RowStyle {
    static func completionTime(_ row: TaskRow, now: Double) -> String {
        let end = row.completedEnd ?? now
        let date = Date(timeIntervalSince1970: end)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: now))
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
        if days <= 0 { return MonitorRules.agoText(now - end) }
        let clock = String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        if days == 1 { return "昨天 " + clock }
        if days < 7 { return "周" + String(Array("日一二三四五六")[calendar.component(.weekday, from: date) - 1]) + " " + clock }
        let year = calendar.component(.year, from: date)
        let prefix = year == calendar.component(.year, from: today) ? "" : String(year) + "年"
        return prefix + String(calendar.component(.month, from: date)) + "月" + String(calendar.component(.day, from: date)) + "日"
    }

    static func accent(_ model: TaskPresentation) -> Color {
        switch model.accent {
        case .normal: return Palette.live
        case .waiting: return Palette.amber
        case .quiet: return Palette.neutral
        case .finishing: return Palette.blue
        case .unknown: return Palette.neutral
        }
    }

    static func icon(_ model: TaskPresentation, _ row: TaskRow) -> String {
        switch model.kind {
        case .waitingForYou: return "hand.raised.fill"
        case .quiet: return "pause.fill"
        case .finishing: return "ellipsis.bubble"
        default: return row.operation == nil ? "brain" : "terminal.fill"
        }
    }

    static func completedAccent(_ status: String?) -> Color {
        switch status {
        case "completed": return Palette.success
        case "failed", "error": return Palette.failure
        case "interrupted", "cancelled", "canceled": return Palette.amber
        default: return Palette.neutral
        }
    }

    static func startText(_ start: Double) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = Calendar.current.isDateInToday(Date(timeIntervalSince1970: start)) ? "HH:mm:ss" : "M\u{6708}d\u{65e5} HH:mm"
        return formatter.string(from: Date(timeIntervalSince1970: start))
    }
}

/// One label/value pair, used by the inline detail block and by the card.
struct DetailLine: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.tertiary).frame(width: 48, alignment: .leading)
            Text(value).font(.system(size: 11)).foregroundStyle(Palette.secondary).lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

enum CardMetrics {
    static let width: CGFloat = 320
}

/// Floating card for the row under the pointer. It repeats the facts of the
/// inline detail block and adds the jump action, so the pointer never has to
/// travel back to the row to open Codex.
struct HoverCardView: View {
    @ObservedObject var store: MonitorStore
    let rowId: String

    var body: some View {
        if let row = store.live.first(where: { $0.id == rowId }) {
            card(row)
        } else if let row = store.recent.first(where: { $0.id == rowId }) {
            completedCard(row)
        } else {
            Color.clear.frame(width: CardMetrics.width, height: 1)
        }
    }

    private func completedCard(_ row: TaskRow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            completedCardHeader(row)
            completedCardTitle(row)
            completedCardStatus(row)
            Rectangle().fill(Palette.stroke).frame(height: 1).padding(.vertical, 9)
            completedCardFacts(row)
            Rectangle().fill(Palette.stroke).frame(height: 1).padding(.vertical, 9)
            completedCardFooter(row)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(width: CardMetrics.width, alignment: .leading)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return shape.fill(Palette.paper)
            .overlay(shape.stroke(Palette.stroke))
            .shadow(color: .black.opacity(0.20), radius: 14, y: 5)
    }

    private func completedCardHeader(_ row: TaskRow) -> some View {
        HStack(spacing: 6) {
            Circle().fill(RowStyle.completedAccent(row.completedTurn?.status)).frame(width: 5, height: 5)
            Text(row.displayProject).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
            if row.isSide { SideBadge(closed: row.sideTabClosed) }
            Spacer(minLength: 0)
        }
    }

    private func completedCardTitle(_ row: TaskRow) -> some View {
        Text(row.title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.primary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 5)
    }

    private func completedCardStatus(_ row: TaskRow) -> some View {
        let accent = RowStyle.completedAccent(row.completedTurn?.status)
        let ago = RowStyle.completionTime(row, now: store.displayNow)
        return HStack(spacing: 5) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 9.5, weight: .medium)).foregroundStyle(accent).frame(width: 12)
            Text(MonitorRules.outcomeText(row.completedTurn?.status)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.primary.opacity(0.88)).lineLimit(1)
            Text(ago + "完成").font(.system(size: 10, weight: .medium)).foregroundStyle(accent)
            Spacer(minLength: 0)
        }
        .padding(.top, 6)
    }

    private func completedCardFacts(_ row: TaskRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let start = row.completedTurn?.start { DetailLine(label: "开始时间", value: RowStyle.startText(start)) }
            if let end = row.completedEnd { DetailLine(label: "结束时间", value: RowStyle.startText(end)) }
            if let d = row.completedTurn?.duration, d > 0 { DetailLine(label: "耗时", value: MonitorRules.shortDuration(d)) }
            if let modelName = row.model?.nonempty {
                let short = modelName.split(separator: "/").last.map(String.init) ?? modelName
                DetailLine(label: "模型", value: short + (row.effort?.nonempty.map { " · " + $0 } ?? ""))
            }
            if row.isSide { DetailLine(label: "标签状态", value: row.sideTabLabel) }
            if row.isSide, let path = row.projectPath?.nonempty { DetailLine(label: "工作目录", value: path) }
            DetailLine(label: "说明", value: row.isSide ? "“打开此对话”会单独打开侧边对话，不会恢复分屏。" : "本轮已结束，可在 Codex 中查看完整对话与结果。")
        }
    }

    private func completedCardFooter(_ row: TaskRow) -> some View {
        let ago = RowStyle.completionTime(row, now: store.displayNow)
        return HStack(spacing: 8) {
            if !row.isSide {
                Text(MonitorRules.outcomeText(row.completedTurn?.status) + " · " + ago).font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 0)
            if row.canOpenInCodex { openActions(row) }
        }
    }

    @ViewBuilder private func openActions(_ row: TaskRow) -> some View {
        if row.isSide, let parent = row.parentThreadId?.nonempty {
            openButton("打开主对话", target: parent) { store.open(row, parent: true) }
        }
        openButton(row.isSide ? "打开此对话" : "在 Codex 打开", target: row.id) { store.open(row) }
    }

    private func openButton(_ title: String, target: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if store.openingId == target { ProgressView().controlSize(.mini).frame(width: 9, height: 9) }
                Text(store.openingId == target ? "打开中" : title).font(.system(size: 11, weight: .medium))
                Image(systemName: "arrow.up.forward").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(Palette.primary.opacity(0.80))
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.hover))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(store.openingId != nil)
        .help(title)
    }

    private func card(_ row: TaskRow) -> some View {
        let now = store.displayNow
        let model = row.presentation(now: now)
        let accent = RowStyle.accent(model)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 5, height: 5)
                Text(row.displayProject).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondary).lineLimit(1)
                if row.isSide { SideBadge() }
                if row.isSubtask { subtaskBadge }
                Spacer(minLength: 0)
            }
            Text(row.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)
            HStack(spacing: 5) {
                Image(systemName: RowStyle.icon(model, row)).font(.system(size: 9.5, weight: .medium)).foregroundStyle(accent).frame(width: 12)
                Text(row.phaseSummary(now: now)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.primary.opacity(0.88)).lineLimit(1)
                Text(MonitorRules.compactDuration(row.phaseElapsed(now: now))).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(accent)
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
            Rectangle().fill(Palette.stroke).frame(height: 1).padding(.vertical, 9)
            VStack(alignment: .leading, spacing: 6) {
                DetailLine(label: "阶段说明", value: model.detail)
                if row.isSide { DetailLine(label: "标签状态", value: row.sideTabLabel) }
                if let operation = row.operation, let name = operation.name?.nonempty {
                    DetailLine(label: "当前调用", value: name + (operation.target?.nonempty.map { " · " + $0 } ?? ""))
                }
                if let start = row.startTime { DetailLine(label: "开始时间", value: RowStyle.startText(start)) }
                if let stageHint = row.stage?.hint?.nonempty { DetailLine(label: "计时口径", value: stageHint) }
                if let eta = row.eta, let range = row.etaRange(now: now) {
                    DetailLine(label: "预估依据", value: (eta.same ? "同项目" : "跨项目") + " " + String(eta.n) + " 个已完成轮次 · 结束区间 " + MonitorRules.timeRange(range) + " · 仅供参考")
                }
                if let note = row.displayNote { DetailLine(label: "最近进度", value: note) }
                if let modelName = row.model?.nonempty {
                    let short = modelName.split(separator: "/").last.map(String.init) ?? modelName
                    DetailLine(label: "模型", value: short + (row.effort?.nonempty.map { " · " + $0 } ?? ""))
                }
            }
            Rectangle().fill(Palette.stroke).frame(height: 1).padding(.vertical, 9)
            HStack(spacing: 8) {
                Text("已运行 " + MonitorRules.compactDuration(row.elapsed(now: now))).font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
                Spacer(minLength: 0)
                if row.canOpenInCodex {
                    openActions(row)
                } else {
                    Text("子任务 · 由主对话驱动").font(.system(size: 10.5)).foregroundStyle(Palette.tertiary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(width: CardMetrics.width, alignment: .leading)
        .background(cardBackground)
    }

    private var subtaskBadge: some View {
        Text("子任务")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Palette.hover))
            .fixedSize()
    }
}

// MARK: Anchored panel chrome

/// One shape for the rounded body and the pointer, so the material, the border
/// and the arrow share a single fill. A native popover draws its own chrome
/// and leaves a system band above the content whenever its window is taller
/// than the content it hosts.
struct PanelShape: Shape {
    let arrowX: CGFloat
    var arrowHeight: CGFloat = PanelMetrics.arrowHeight
    var arrowHalfWidth: CGFloat = 8
    var radius: CGFloat = PanelMetrics.cornerRadius

    func path(in rect: CGRect) -> Path {
        let bodyTop = rect.minY + arrowHeight
        let body = CGRect(x: rect.minX, y: bodyTop, width: rect.width, height: max(0, rect.height - arrowHeight))
        var path = Path()
        path.move(to: CGPoint(x: arrowX, y: rect.minY))
        path.addLine(to: CGPoint(x: arrowX - arrowHalfWidth, y: bodyTop + 1))
        path.addLine(to: CGPoint(x: arrowX + arrowHalfWidth, y: bodyTop + 1))
        path.closeSubpath()
        path.addRoundedRect(in: body, cornerSize: CGSize(width: radius, height: radius))
        return path
    }
}

/// The window content: a pointer strip above the body, and the body itself
/// pinned to the exact height the layout engine computed.
struct AnchoredPanelView: View {
    @ObservedObject var store: MonitorStore
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: PanelMetrics.arrowHeight)
            DesktopPanel(store: store, close: close, measuring: false, panelHeight: store.panelHeight, listHeight: store.listHeight)
        }
        .frame(width: PanelMetrics.width, height: store.panelHeight + PanelMetrics.arrowHeight, alignment: .top)
        .background(
            ZStack {
                PanelShape(arrowX: store.arrowX).fill(LinearGradient(colors: [Palette.top, Palette.bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                PanelShape(arrowX: store.arrowX).stroke(Color.black.opacity(0.10), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.20), radius: 14, y: 5)
        )
    }
}

/// Measures the panel content off screen and turns it into the two numbers the
/// window needs: the body height and the height the task list may use.
@MainActor
enum PanelLayoutEngine {
    static func naturalHeight(store: MonitorStore) -> CGFloat {
        let controller = NSHostingController(rootView: DesktopPanel(store: store, close: {}, measuring: true))
        let view = controller.view
        view.frame = NSRect(x: 0, y: 0, width: PanelMetrics.width, height: 200)
        view.layoutSubtreeIfNeeded()
        var fitted = view.fittingSize.height
        view.frame = NSRect(x: 0, y: 0, width: PanelMetrics.width, height: max(fitted, 100))
        view.layoutSubtreeIfNeeded()
        fitted = view.fittingSize.height
        let chrome = PanelMetrics.chromeHeight(searchVisible: store.searchVisible) + (store.showsOfflineNotice ? PanelMetrics.noticeHeight : 0)
        let height = fitted.isFinite && fitted > chrome ? min(fitted, 3000) : chrome + 60
        NSLog("panel natural height: fitted=\(fitted) chrome=\(chrome)")
        return height
    }

    static func layout(store: MonitorStore, maxHeight: CGFloat) -> (panel: CGFloat, list: CGFloat) {
        let chrome = PanelMetrics.chromeHeight(searchVisible: store.searchVisible) + (store.showsOfflineNotice ? PanelMetrics.noticeHeight : 0)
        let natural = naturalHeight(store: store)
        let listNatural = max(0, natural - chrome)
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        let cap = max(300, min(maxHeight, screenHeight - 40))
        let list = min(listNatural, max(120, cap - chrome))
        return (chrome + list, list)
    }
}
