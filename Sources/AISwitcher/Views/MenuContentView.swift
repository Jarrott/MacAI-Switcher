import AppKit
import SwiftUI

/// Compact menu-bar dropdown containing account usage, drag reordering, and app actions.
/// The fixed metrics intentionally follow native macOS menu density.
struct MenuContentView: View {
    @Bindable var accounts: AccountsManager
    var loc: LocalizationManager
    var onQuit: () -> Void
    /// Preview mode suppresses live synchronization and gives auxiliary popovers a solid fill.
    /// Native material follows appearance/accessibility; hidden preview hosts use its safe fallback.
    var solidBackground: Bool = false

    private nonisolated static let reorderCoordinateSpace = "menu-accounts-space"

    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var showAccountSwitcher = false
    @State private var settingsRowHovering = false
    @State private var accountSwitcherHovering = false
    @State private var accountSwitcherDismissTask: Task<Void, Never>?

    // Drag-reordering state for provider sections.
    @State private var draggingProvider: Provider?
    @State private var providerDragOffset: CGFloat = 0
    @State private var providerDropIndex: Int?
    @State private var providerFrames: [Provider: CGRect] = [:]
    @State private var dragStartProviderFrames: [Provider: CGRect] = [:]

    // Drag-reordering state for accounts inside one provider section.
    @State private var draggingAccountID: UUID?
    @State private var draggingAccountProvider: Provider?
    @State private var accountDragOffset: CGFloat = 0
    @State private var accountDropIndex: Int?
    @State private var accountFrames: [UUID: CGRect] = [:]
    @State private var dragStartAccountFrames: [UUID: CGRect] = [:]

    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme
    private var contentWidth: CGFloat {
        browser.layout.contentWidth(availableWidth: maximumSize.width)
    }
    private var usesGrid: Bool { browser.layout.usesGrid(availableWidth: maximumSize.width) }

    private enum FooterAction: Hashable { case add, settings, refresh }
    @FocusState private var focusedAction: FooterAction?
    @State private var browser = MenuAccountBrowserState()
    @State private var documentHeight: CGFloat = 1
    @State private var headerHeight: CGFloat = 90
    @State private var footerHeight: CGFloat = 48
    @State private var gutter: CGFloat = 0
    @State private var cliFrame: CGRect = .zero
    @Environment(\.menuPanelMaximumSize) private var maximumSize
    @Environment(\.menuPanelScrollerStyle) private var scrollerStyle
    var onDismiss: () -> Void = { MenuBarPanelController.shared.close() }

    /// Build one presentation with transient browsing state. Supplying state supports isolated
    /// native-host regression tests; neither construction nor browsing issues provider commands.
    init(
        accounts: AccountsManager, loc: LocalizationManager, onQuit: @escaping () -> Void,
        solidBackground: Bool = false, browser: MenuAccountBrowserState = MenuAccountBrowserState(),
        onDismiss: @escaping () -> Void = { MenuBarPanelController.shared.close() }
    ) {
        self.accounts = accounts
        self.loc = loc
        self.onQuit = onQuit
        self.solidBackground = solidBackground
        self.onDismiss = onDismiss
        _browser = State(initialValue: browser)
    }

    var body: some View {
        let width = min(contentWidth + gutter, maximumSize.width)
        let height = max(
            1, min(documentHeight, min(640, maximumSize.height) - headerHeight - footerHeight - 2))
        VStack(spacing: 0) {
            navigation(width: width)
            Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1)
            documentViewport(height: height)
            Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1)
            footer
                .frame(width: max(1, width - gutter), alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    footerHeight = $0
                }
        }
        .frame(width: width)
        .menuGlassPanel(
            solidBackground: solidBackground, cornerRadius: 18, castsShadow: !solidBackground
        )
        .onChange(of: browser.layout) { _, _ in resetDragState() }
        .onChange(of: browser.query) { _, _ in projectionChanged() }
        .onChange(of: browser.provider) { _, _ in projectionChanged() }
        .onChange(of: accounts.accounts.map(\.id)) { _, _ in
            resetDragState()
            browser.reconcile(
                accounts: accounts.accounts, activeAccountIDs: accounts.activeAccountIDs)
        }
        .onChange(of: browser.filtered(accounts.accounts).map(\.id)) { _, _ in
            browser.reconcile(
                accounts: accounts.accounts, activeAccountIDs: accounts.activeAccountIDs)
        }
        .onChange(of: accounts.activeAccountIDs) { _, activeIDs in
            browser.reconcile(accounts: accounts.accounts, activeAccountIDs: activeIDs)
        }
        .onExitCommand {
            if browser.query.isEmpty { onDismiss() } else { browser.query = "" }
        }
        .onChange(of: showAccountSwitcher) { _, shown in
            if !shown { resetAccountSwitcherHoverState() }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
        ) { _ in
            dismissAccountSwitcher()
            resetDragState()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: MenuBarPanelController.didCloseNotification)
        ) { _ in
            dismissAccountSwitcher()
            resetDragState()
        }
        .onAppear {
            if !solidBackground {
                browser.resetPresentation()
                _ = accounts.syncAntigravityAccounts()
            }
            browser.reconcile(
                accounts: accounts.accounts, activeAccountIDs: accounts.activeAccountIDs)
        }
        .onDisappear {
            dismissAccountSwitcher()
            resetDragState()
        }
    }

    /// Keep fixed navigation aligned with document content, excluding the measured native gutter.
    private func navigation(width: CGFloat) -> some View {
        MenuNavigationView(
            browser: browser, accounts: accounts, loc: loc,
            launchAtLogin: launchAtLogin,
            onLaunchAtLogin: { launchAtLogin = LaunchAtLogin.setEnabled(!launchAtLogin) },
            onQuit: onQuit, onDismiss: onDismiss
        )
        .environment(\.menuPanelContentWidth, max(1, width - gutter))
        .frame(width: max(1, width - gutter), alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            headerHeight = $0
        }
    }

    /// Bridge the single scroll document with explicit appearance; AppKit supplies system accessibility preferences.
    private func documentViewport(height: CGFloat) -> some View {
        MenuDocumentViewport(
            content: AnyView(
                accountDocument
                    .environment(\.colorScheme, scheme)
                    .environment(\.menuPanelContentWidth, contentWidth)),
            contentWidth: contentWidth,
            style: scrollerStyle, request: browser.scrollRequest, targets: scrollTargets,
            onSizeChange: documentSizeDidChange
        )
        .frame(height: height)
        .accessibilityIdentifier("menu.accountViewport")
    }

    /// Consume native document/gutter measurements without issuing account commands or resizing the screen.
    private func documentSizeDidChange(_ size: CGSize) {
        documentHeight = size.height
        let requestedWidth: CGFloat = contentWidth
        gutter = Swift.max(CGFloat.zero, size.width - requestedWidth)
    }

    /// Fixed common actions retain their original commands; the separate hover switcher remains bounded.
    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                presentWindow(id: AppWindowID.addAccount)
            } label: {
                Label(
                    loc.string(contentWidth < 340 ? "menu.add_short" : "menu.add_account"),
                    systemImage: "plus")
            }
            .frame(minHeight: 28).contentShape(Rectangle())
            .keyboardShortcut("n")
            .accessibilityLabel(loc.string("menu.add_account"))
            .accessibilityIdentifier("menu.addAccount")
            .focused($focusedAction, equals: .add)
            .background(MenuRowBackground(isHighlighted: focusedAction == .add))
            Button(action: openAccountSettings) {
                Label(loc.string("menu.settings_short"), systemImage: "gearshape")
            }
            .frame(minHeight: 28).contentShape(Rectangle())
            .accessibilityLabel(loc.string("menu.account_settings"))
            .help(loc.string("menu.account_settings"))
            .accessibilityIdentifier("menu.settings")
            .focused($focusedAction, equals: .settings)
            .background(MenuRowBackground(isHighlighted: focusedAction == .settings))
            .onHover(perform: updateSettingsRowHover)
            .popover(
                isPresented: $showAccountSwitcher, attachmentAnchor: .rect(.bounds),
                arrowEdge: .trailing
            ) {
                AccountSwitcherPopover(
                    accounts: accounts, loc: loc, solidBackground: solidBackground,
                    onSelect: selectAccountFromSwitcher, onOpenSettings: openAccountSettings
                )
                .onHover(perform: updateAccountSwitcherHover)
            }
            Spacer(minLength: 4)
            Button {
                Task { await accounts.refreshAll(retryingRejectedLogins: true) }
            } label: {
                if accounts.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Label(loc.string("menu.refresh_short"), systemImage: "arrow.clockwise")
                }
            }
            .frame(width: 84, height: 28)
            .keyboardShortcut("r").disabled(accounts.isRefreshing)
            .accessibilityIdentifier("menu.refresh")
            .focused($focusedAction, equals: .refresh)
            .background(MenuRowBackground(isHighlighted: focusedAction == .refresh))
            .accessibilityLabel(
                loc.string(accounts.isRefreshing ? "menu.refreshing" : "menu.refresh"))
        }
        .font(.system(size: 13.25)).controlSize(.small)
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .frame(minHeight: 28)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .accessibilityIdentifier("menu.fixedActions")
    }

    /// Only this document scrolls. All/Google own the independent CLI; explicit navigation reveals it.
    private var accountDocument: some View {
        let filtered = browser.filtered(accounts.orderedAccounts)
        let providers = accounts.visibleProviders.filter { provider in
            filtered.contains { $0.provider == provider }
        }
        return VStack(alignment: .leading, spacing: 8) {
            if filtered.isEmpty {
                VStack(spacing: 10) {
                    Text(
                        loc.string(
                            accounts.accounts.isEmpty ? "menu.no_accounts" : "menu.no_matches"))
                    if browser.hasSearch || browser.provider != nil {
                        Button(loc.string("menu.clear_filters")) {
                            browser.query = ""
                            browser.provider = nil
                        }
                    }
                }
                .font(.system(size: 13.25)).frame(maxWidth: .infinity).padding(.vertical, 24)
            }
            if usesGrid {
                if let id = browser.expandedAccountID,
                    let account = filtered.first(where: { $0.id == id })
                {
                    Button {
                        browser.toggleDetails(id)
                    } label: {
                        Label(loc.string("menu.back_accounts"), systemImage: "chevron.left")
                    }.buttonStyle(.borderless).accessibilityIdentifier("menu.backAccounts")
                    accountCardRow(account: account, index: 0, providerAccounts: [account])
                } else {
                    HStack {
                        Text(loc.string("menu.remaining_header"))
                        Spacer()
                        Button(loc.string("menu.reorder_short")) { browser.selectLayout(.single) }
                            .buttonStyle(.borderless).disabled(browser.hasSearch)
                    }.font(.system(size: 11.5)).foregroundStyle(.secondary)
                    ForEach(Array(stride(from: 0, to: filtered.count, by: 2)), id: \.self) {
                        start in
                        HStack(alignment: .top, spacing: 10) {
                            accountCardRow(
                                account: filtered[start], index: start, providerAccounts: filtered)
                            if start + 1 < filtered.count {
                                accountCardRow(
                                    account: filtered[start + 1], index: start + 1,
                                    providerAccounts: filtered)
                            } else if filtered.count > 1 {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                if !filtered.isEmpty {
                    Text(loc.string("menu.remaining_header"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                    providerSection(provider: provider, providerIndex: index, providers: providers)
                }
            }
            if browser.showsCLI && accounts.currentAntigravityUsage.isVisible {
                currentCLISection
            }
        }
        .coordinateSpace(name: Self.reorderCoordinateSpace)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var scrollTargets: [MenuAccountBrowserState.Target: CGRect] {
        var result = Dictionary(
            uniqueKeysWithValues: accountFrames.map {
                (MenuAccountBrowserState.Target.account($0.key), $0.value)
            })
        if cliFrame != .zero { result[.currentCLI] = cliFrame }
        return result
    }

    /// Cancel drag snapshots before changing the displayed projection; canonical order stays untouched.
    private func projectionChanged() {
        resetDragState()
        browser.projectionChanged(accounts: accounts.accounts)
    }

    @ViewBuilder
    private func providerSection(
        provider: Provider,
        providerIndex: Int,
        providers: [Provider]
    ) -> some View {
        let providerAccounts = browser.filtered(accounts.accounts(for: provider))
        let isDraggingThisSection = draggingProvider == provider
        let showTopIndicator = draggingProvider != nil && providerDropIndex == providerIndex
        let showBottomIndicator =
            draggingProvider != nil
            && providerIndex == providers.count - 1
            && providerDropIndex == providers.count

        ProviderSectionView(
            provider: provider,
            accountCount: providerAccounts.count,
            canReorder: providers.count > 1 && !browser.hasSearch && browser.provider == nil,
            isDragging: isDraggingThisSection,
            dragCoordinateSpace: Self.reorderCoordinateSpace,
            onDragChanged: { value in
                handleProviderDragChanged(provider: provider, value: value, providers: providers)
            },
            onDragEnded: handleProviderDragEnded
        ) {
            ForEach(Array(providerAccounts.enumerated()), id: \.element.id) { idx, account in
                accountCardRow(
                    account: account,
                    index: idx,
                    providerAccounts: providerAccounts
                )
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(Self.reorderCoordinateSpace))
        } action: { frame in
            if draggingProvider == nil && draggingAccountID == nil {
                providerFrames[provider] = frame
            }
        }
        .offset(y: isDraggingThisSection ? providerDragOffset : 0)
        .zIndex(isDraggingThisSection || draggingAccountProvider == provider ? 20 : 0)
        .overlay(alignment: .top) {
            if showTopIndicator, let moving = draggingProvider {
                DropInsertionIndicator(color: moving.menuAccentColor)
                    .padding(.horizontal, 6)
                    .offset(y: -5)
            }
        }
        .overlay(alignment: .bottom) {
            if showBottomIndicator, let moving = draggingProvider {
                DropInsertionIndicator(color: moving.menuAccentColor)
                    .padding(.horizontal, 6)
                    .offset(y: 5)
            }
        }
    }

    /// Read-only Google subsection follows saved accounts and has no selection or drag gesture.
    /// Provider/account ordering and account-count persistence remain entirely unchanged.
    private var currentCLISection: some View {
        CurrentAntigravityUsageView(state: accounts.currentAntigravityUsage, locale: loc.locale)

            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(Self.reorderCoordinateSpace))
            } action: {
                cliFrame = $0
            }
    }

    @ViewBuilder
    private func accountCardRow(
        account: Account,
        index: Int,
        providerAccounts: [Account]
    ) -> some View {
        let isDraggingThisAccount = draggingAccountID == account.id
        let isTargetProvider = draggingAccountProvider == account.provider
        let showTopIndicator = isTargetProvider && accountDropIndex == index
        let showBottomIndicator =
            isTargetProvider
            && index == providerAccounts.count - 1
            && accountDropIndex == providerAccounts.count

        VStack(spacing: 0) {
            CompactAccountRow(
                account: account, isActive: accounts.isActive(account),
                isExpanded: browser.expandedAccountID == account.id,
                isRefreshing: accounts.isRefreshing,
                isSwitching: browser.pending[account.provider] != nil,
                refreshError: accounts.refreshError(for: account),
                switchError: browser.switchErrors[account.id],
                locale: loc.locale,
                canReorder: !usesGrid && providerAccounts.count > 1 && !browser.hasSearch,
                dragCoordinateSpace: Self.reorderCoordinateSpace,
                onDragChanged: { value in
                    handleAccountDragChanged(
                        account: account, value: value, providerAccounts: providerAccounts)
                },
                onDragEnded: handleAccountDragEnded,
                onBrowse: { browser.toggleDetails(account.id) },
                onSwitch: {
                    Task { await browser.switchAccount(id: account.id, manager: accounts) }
                }, grid: usesGrid
            ) {
                AccountCardView(
                    account: account, isActive: accounts.isActive(account),
                    isRefreshing: accounts.isRefreshing, isResetting: accounts.isResetting(account),
                    errorMessage: accounts.refreshError(for: account), locale: loc.locale,
                    showsTitle: false,
                    onSelect: {},
                    onConsumeReset: { creditID in
                        guard let latest = accounts.accounts.first(where: { $0.id == account.id })
                        else {
                            throw UsageService.FetchError.noCredentials
                        }
                        return try await accounts.consumeResetCredit(
                            for: latest, creditID: creditID)
                    })
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(Self.reorderCoordinateSpace))
            } action: { frame in
                if draggingProvider == nil && draggingAccountID == nil {
                    accountFrames[account.id] = frame
                }
            }
            .offset(y: isDraggingThisAccount ? accountDragOffset : 0)
            .zIndex(isDraggingThisAccount ? 30 : 0)
            .overlay(alignment: .top) {
                if showTopIndicator {
                    DropInsertionIndicator(color: account.provider.menuAccentColor)
                        .padding(.horizontal, 12)
                        .offset(y: -1)
                }
            }
            .overlay(alignment: .bottom) {
                if showBottomIndicator {
                    DropInsertionIndicator(color: account.provider.menuAccentColor)
                        .padding(.horizontal, 12)
                        .offset(y: 1)
                }
            }

        }
    }

    private func handleProviderDragChanged(
        provider: Provider,
        value: DragGesture.Value,
        providers: [Provider]
    ) {
        guard draggingAccountID == nil, providers.count > 1, !browser.hasSearch,
            browser.provider == nil
        else { return }
        if draggingProvider == nil {
            draggingProvider = provider
            dragStartProviderFrames = providerFrames
        }
        guard draggingProvider == provider else { return }
        providerDragOffset = value.translation.height
        let target = ReorderGeometry.targetIndex(
            forDragY: value.location.y,
            orderedIDs: providers,
            frames: dragStartProviderFrames
        )
        if let sourceIndex = providers.firstIndex(of: provider),
            ReorderGeometry.movesItem(from: sourceIndex, to: target)
        {
            providerDropIndex = target
        } else {
            providerDropIndex = nil
        }
    }

    private func handleProviderDragEnded() {
        let moving = draggingProvider
        let target = providerDropIndex
        resetDragState()
        if let moving, let target {
            withAnimation(.snappy(duration: 0.2)) {
                accounts.moveProvider(moving, toVisibleIndex: target)
            }
        }
    }

    private func handleAccountDragChanged(
        account: Account,
        value: DragGesture.Value,
        providerAccounts: [Account]
    ) {
        guard draggingProvider == nil, providerAccounts.count > 1, !browser.hasSearch else {
            return
        }
        if draggingAccountID == nil {
            draggingAccountID = account.id
            draggingAccountProvider = account.provider
            dragStartAccountFrames = accountFrames
        }
        guard draggingAccountID == account.id else { return }
        accountDragOffset = value.translation.height
        let orderedIDs = providerAccounts.map(\.id)
        let target = ReorderGeometry.targetIndex(
            forDragY: value.location.y,
            orderedIDs: orderedIDs,
            frames: dragStartAccountFrames
        )
        if let sourceIndex = orderedIDs.firstIndex(of: account.id),
            ReorderGeometry.movesItem(from: sourceIndex, to: target)
        {
            accountDropIndex = target
        } else {
            accountDropIndex = nil
        }
    }

    private func handleAccountDragEnded() {
        let movingID = draggingAccountID
        let target = accountDropIndex
        resetDragState()
        if let movingID, let target {
            withAnimation(.snappy(duration: 0.2)) {
                accounts.moveAccount(movingID, toIndexInProvider: target)
            }
        }
    }

    private func resetDragState() {
        draggingProvider = nil
        providerDragOffset = 0
        providerDropIndex = nil
        dragStartProviderFrames = [:]
        draggingAccountID = nil
        draggingAccountProvider = nil
        accountDragOffset = 0
        accountDropIndex = nil
        dragStartAccountFrames = [:]
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.15))
            .frame(height: 1)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
    }

    /// Return providers that have accounts in the requested order (defaulting to `Provider.allCases`).
    nonisolated static func visibleProviders(
        in accounts: [Account],
        order: [Provider] = Provider.allCases
    ) -> [Provider] {
        AccountsManager.visibleProviders(in: accounts, order: order)
    }

    /// Activate the menu-bar agent and open a dedicated SwiftUI utility window.
    private func presentWindow(id: String) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
    }

    /// Track Account Settings hover and open its account switcher immediately.
    private func updateSettingsRowHover(_ isHovering: Bool) {
        settingsRowHovering = isHovering
        if isHovering {
            accountSwitcherDismissTask?.cancel()
            showAccountSwitcher = true
        } else {
            scheduleAccountSwitcherDismissal()
        }
    }

    /// Keep the submenu open while the pointer crosses into or remains inside it.
    private func updateAccountSwitcherHover(_ isHovering: Bool) {
        accountSwitcherHovering = isHovering
        if isHovering {
            accountSwitcherDismissTask?.cancel()
        } else {
            scheduleAccountSwitcherDismissal()
        }
    }

    /// Delay dismissal long enough for the pointer to cross the popover gap.
    private func scheduleAccountSwitcherDismissal() {
        accountSwitcherDismissTask?.cancel()
        accountSwitcherDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, !settingsRowHovering, !accountSwitcherHovering else {
                return
            }
            showAccountSwitcher = false
        }
    }

    /// Activate a submenu account and close the hover surface.
    private func selectAccountFromSwitcher(_ account: Account) {
        if !accounts.isActive(account) {
            Task { await browser.switchAccount(id: account.id, manager: accounts) }
        }
        dismissAccountSwitcher()
    }

    /// Open full account management from the hover submenu.
    private func openAccountSettings() {
        dismissAccountSwitcher()
        presentWindow(id: AppWindowID.accountSettings)
    }

    /// Cancel hover bookkeeping and close the account switcher immediately.
    private func dismissAccountSwitcher() {
        resetAccountSwitcherHoverState()
        showAccountSwitcher = false
    }

    /// Clear stale hover state after native or application-driven focus loss.
    private func resetAccountSwitcherHoverState() {
        accountSwitcherDismissTask?.cancel()
        accountSwitcherDismissTask = nil
        settingsRowHovering = false
        accountSwitcherHovering = false
    }

    /// Format a trial duration as "2d 16h 52m" / "2天 16小时 52分".
    static func trialText(_ interval: TimeInterval, loc: LocalizationManager) -> String {
        let total = Int(max(0, interval))
        let d = total / 86_400
        let h = (total % 86_400) / 3_600
        let m = (total % 3_600) / 60
        return String(format: loc.string("trial.days_hours_minutes"), d, h, m)
    }

    /// Format accumulated runtime without seconds so the menu can update once per minute.
    static func runtimeText(_ interval: TimeInterval, loc: LocalizationManager) -> String {
        let totalMinutes = Int(max(0, interval)) / 60
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return String(
                format: loc.string("runtime.days_hours_minutes"),
                days,
                hours,
                minutes
            )
        }
        if hours > 0 {
            return String(format: loc.string("runtime.hours_minutes"), hours, minutes)
        }
        return String(format: loc.string("runtime.minutes"), minutes)
    }
}
