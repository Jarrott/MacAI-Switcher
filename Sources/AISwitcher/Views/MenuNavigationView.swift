import SwiftUI

/// Quiet fixed navigation. Search replaces the title on demand; projection changes never issue commands.
struct MenuNavigationView: View {
    @Bindable var browser: MenuAccountBrowserState
    let accounts: AccountsManager
    let loc: LocalizationManager
    let launchAtLogin: Bool
    let onLaunchAtLogin: () -> Void
    let onQuit: () -> Void
    let onDismiss: () -> Void
    @Environment(\.menuPanelMaximumSize) private var maximumSize
    @FocusState private var searching: Bool
    @State private var showsSearch = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if showsSearch || browser.hasSearch {
                    TextField(loc.string("menu.search"), text: $browser.query)
                        .textFieldStyle(.plain).font(.system(size: 13.25))
                        .focused($searching)
                        .accessibilityIdentifier("menu.search")
                        // Native text input consumes marked-text cancellation before this command.
                        .onExitCommand {
                            if browser.query.isEmpty { onDismiss() } else { browser.query = "" }
                        }
                    Button {
                        browser.query = ""
                        showsSearch = false
                        searching = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(loc.string("menu.clear_search"))
                } else {
                    Text("AI Switcher").font(.system(size: 17, weight: .semibold))
                    Spacer(minLength: 4)
                }
                Button(action: revealSearch) { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f")
                    .help(loc.string("menu.find"))
                    .accessibilityLabel(loc.string("menu.find"))
                    .accessibilityIdentifier("menu.find")
                    .buttonStyle(.borderless)
                Menu {
                    Section(loc.string("menu.locate_current")) {
                        ForEach(accounts.visibleProviders) { provider in
                            if accounts.activeAccountIDs[provider] != nil {
                                Button(provider.displayName) {
                                    browser.locateCurrent(provider, manager: accounts)
                                }
                            }
                        }
                    }
                    if accounts.currentAntigravityUsage.isVisible {
                        Button(action: browser.locateCLI) {
                            Label(loc.string("menu.cli_unbound"), systemImage: "terminal")
                        }
                        .accessibilityIdentifier("menu.locateCLI")
                    }
                } label: {
                    Image(systemName: "scope")
                }
                .fixedSize()
                .disabled(
                    accounts.activeAccountIDs.isEmpty && !accounts.currentAntigravityUsage.isVisible
                )
                .help(loc.string("menu.locate_current_hint"))
                .accessibilityLabel(loc.string("menu.navigate"))
                .accessibilityIdentifier("menu.locateCurrent")
                Button(action: browser.changeLayout) {
                    Image(
                        systemName: browser.layout == .grid
                            ? "rectangle.grid.1x2" : "square.grid.2x2")
                }
                .buttonStyle(.borderless)
                .disabled(maximumSize.width < 560)
                .help(
                    loc.string(
                        maximumSize.width < 560
                            ? "menu.layout_narrow"
                            : browser.layout == .grid ? "menu.layout_single" : "menu.layout_grid")
                )
                .accessibilityLabel(loc.string("menu.layout"))
                .accessibilityValue(
                    loc.string(
                        browser.layout.usesGrid(availableWidth: maximumSize.width)
                            ? "menu.layout_grid" : "menu.layout_single")
                )
                .accessibilityIdentifier("menu.layout")
                Menu {
                    Button(loc.string("menu.reorder_list")) { browser.selectLayout(.single) }
                        .disabled(browser.hasSearch).help(loc.string("menu.reorder_filtered"))
                    Divider()
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        Text(
                            String(
                                format: loc.string("runtime.elapsed"),
                                MenuContentView.runtimeText(AppRuntime.elapsed, loc: loc)))
                    }
                    Divider()
                    Toggle(
                        loc.string("menu.launch_at_login"),
                        isOn: Binding(
                            get: { launchAtLogin }, set: { _ in onLaunchAtLogin() })
                    )
                    .keyboardShortcut("l")
                    Divider()
                    Button(loc.string("menu.quit"), action: onQuit).keyboardShortcut("q")
                } label: {
                    Image(systemName: "ellipsis")
                }
                .fixedSize()
                .help(loc.string("menu.more"))
                .accessibilityLabel(loc.string("menu.more"))
            }
            .frame(minHeight: 24)
            .controlSize(.small).menuStyle(.borderlessButton)
            .menuIndicator(.hidden)

            MenuProviderTabs(provider: $browser.provider, loc: loc)

            if browser.hasSearch || browser.provider != nil {
                HStack(spacing: 6) {
                    Text(
                        String(
                            format: loc.string("menu.result_count"),
                            browser.filtered(accounts.accounts).count, accounts.accounts.count))
                    Spacer(minLength: 4)
                    Button(loc.string("menu.clear_filters")) {
                        browser.query = ""
                        browser.provider = nil
                    }.buttonStyle(.borderless)
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .help(browser.hasSearch ? loc.string("menu.reorder_filtered") : "")
            }
            if let trial = accounts.trialRemaining {
                Text(
                    String(
                        format: loc.string("trial.remaining"),
                        MenuContentView.trialText(trial, loc: loc))
                )
                .font(.system(size: 11.5))
                .foregroundStyle(trial <= 86400 ? Color.orange : Color.secondary)
            }
            if let failed = accounts.accounts.first(where: { browser.switchErrors[$0.id] != nil }) {
                Button {
                    browser.locateAccount(failed.id, manager: accounts)
                } label: {
                    Label(
                        loc.string("menu.switch_failed") + " · " + failed.displayLabel,
                        systemImage: "exclamationmark.triangle"
                    ).lineLimit(1)
                }
                .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.orange)
                .help(browser.switchErrors[failed.id] ?? "")
                .accessibilityIdentifier("menu.switchFailure")
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
        .foregroundStyle(.primary)
        .onReceive(
            NotificationCenter.default.publisher(for: MenuBarPanelController.didCloseNotification)
        ) { _ in
            showsSearch = false
            searching = false
        }
    }

    /// Expose native text input and focus it in one action; no search text, scope or model is changed.
    private func revealSearch() {
        showsSearch = true
        searching = true
    }
}
