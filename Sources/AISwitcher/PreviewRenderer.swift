import AppKit
import SwiftUI

/// Offscreen renderer used to verify the UI without a live menu-bar click.
/// Enabled by setting AISWITCHER_RENDER=/path/out.png ; renders the dropdown
/// with mock data for both English and Chinese, then exits.
@MainActor
enum PreviewRenderer {
    /// Render only when explicitly requested, using a hidden native host and 1x bounded bitmap.
    /// No window is ordered; the material deliberately uses its unavailable-window fallback.
    static func runIfRequested() -> Bool {
        guard let out = ProcessInfo.processInfo.environment["AISWITCHER_RENDER"] else {
            return false
        }
        let dark = ProcessInfo.processInfo.environment["AISWITCHER_TEST_APPEARANCE"] == "dark"
        let lang = ProcessInfo.processInfo.environment["AISWITCHER_LANG"] ?? "en"
        LocalizationManager.shared.language = AppLanguage(rawValue: lang) ?? .english

        let mgr = AccountsManager(ephemeral: true)
        if ProcessInfo.processInfo.environment["AISWITCHER_REAL"] != nil {
            // Render whatever is actually persisted (real accounts + usage).
            mgr.loadForPreview()
        } else {
            mgr.installMockData(
                codexAuthError: ProcessInfo.processInfo.environment["AISWITCHER_SCENARIO"]
                    == "codex-auth-error",
                claudeAuthError: ProcessInfo.processInfo.environment["AISWITCHER_SCENARIO"]
                    == "claude-usage-error" ? .waitingForCLI : nil
            )
            if let scenario = ProcessInfo.processInfo.environment["AISWITCHER_SCENARIO"],
                ["google-usage", "google-stale"].contains(scenario)
            {
                mgr.installGooglePreview(stale: scenario == "google-stale")
            }
        }

        let surface = ProcessInfo.processInfo.environment["AISWITCHER_SURFACE"]
        let view: AnyView
        if surface == "account-switcher" {
            view = AnyView(
                AccountSwitcherPopover(
                    accounts: mgr,
                    loc: LocalizationManager.shared,
                    solidBackground: true,
                    onSelect: { _ in },
                    onOpenSettings: {}
                )
                .environment(\.locale, LocalizationManager.shared.locale)
            )
        } else {
            view = AnyView(
                MenuContentView(
                    accounts: mgr,
                    loc: LocalizationManager.shared,
                    onQuit: {},
                    solidBackground: true
                )
                .environment(\.locale, LocalizationManager.shared.locale)
            )
        }

        // NSViewRepresentable scrolling needs a real native host. Keep its window hidden and
        // nonactivating; capture only the bounded viewport, never a full-height document.
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 584, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = MenuPanelHostingView(
            content: AnyView(view.environment(\.colorScheme, dark ? .dark : .light)),
            maximumSize: CGSize(width: 1600, height: 640)
        ) { size in
            panel.setContentSize(size)
        }
        panel.contentView = host
        // Allow asynchronous native tiling and SwiftUI geometry to converge without ordering.
        let deadline = Date().addingTimeInterval(0.6)
        repeat {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        } while Date() < deadline
        defer {
            panel.contentView = nil
            panel.close()
        }
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(host.bounds.width)), pixelsHigh: Int(ceil(host.bounds.height)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        {
            rep.size = host.bounds.size
            host.cacheDisplay(in: host.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: out))
                let renderedSurface = surface ?? "menu"
                FileHandle.standardError.write(
                    "rendered \(lang) \(renderedSurface) -> \(out)\n".data(using: .utf8)!
                )
            }
        }
        return true
    }
}
