import AppKit
import SwiftUI

/// Full-strength WindowServer blur with an opaque fallback for unavailable/hidden native surfaces.
/// This view never changes alpha, orders a window, captures the desktop, or reads account data.
final class MenuMaterialView: NSView {
    let effect = NSVisualEffectView()
    private let fallback = NSView()
    private let mist = NSView()
    private var forceOpaque = false
    private var dark = false
    private var increasedContrast = false
    private(set) var usesOpaqueFallback = true

    /// Install one full-strength blur plus safe fallback/mist layers for the supplied frame.
    /// Only local window/accessibility notifications are observed; no desktop content is read.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for child in [fallback, effect, mist] {
            child.wantsLayer = true
            child.autoresizingMask = [.width, .height]
            addSubview(child)
        }
        effect.material = .menu
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.alphaValue = 1
        NotificationCenter.default.addObserver(
            self, selector: #selector(presentationChanged),
            name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(presentationChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateSurface()
    }
    required init?(coder: NSCoder) { nil }
    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSurface()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
    }
    override func layout() {
        super.layout()
        for child in [fallback, effect, mist] { child.frame = bounds }
    }
    override func viewWillDraw() {
        updateSurface()
        super.viewWillDraw()
    }

    /// Apply SwiftUI appearance/accessibility preferences without changing window state.
    /// - Parameters:
    ///   - dark: Whether the local native surface uses dark appearance.
    ///   - opaque: Explicit preview or accessibility request for a solid backing.
    ///   - increasedContrast: Prefer opaque contrast over decorative material.
    /// - Side effects: Updates local layer colors/visibility. Hidden hosts never claim live blur.
    func configure(dark: Bool, opaque: Bool, increasedContrast: Bool) {
        self.dark = dark
        forceOpaque = opaque
        self.increasedContrast = increasedContrast
        updateSurface()
    }
    @objc private func presentationChanged() { updateSurface() }

    private func updateSurface() {
        usesOpaqueFallback =
            forceOpaque || increasedContrast
            || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || window?.isVisible != true
        let color =
            dark
            ? NSColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1)
            : NSColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1)
        fallback.layer?.backgroundColor = color.cgColor
        fallback.isHidden = !usesOpaqueFallback
        effect.isHidden = usesOpaqueFallback
        effect.alphaValue = 1
        effect.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        mist.isHidden = usesOpaqueFallback
        mist.layer?.backgroundColor = color.withAlphaComponent(dark ? 0.38 : 0.24).cgColor
    }
}

/// Native panel material. All chrome including the legacy gutter shares this one backing view.
struct MenuMaterialBackground: NSViewRepresentable {
    var opaque: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func makeNSView(context: Context) -> MenuMaterialView {
        let view = MenuMaterialView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ view: MenuMaterialView, context: Context) {
        view.configure(
            dark: scheme == .dark, opaque: opaque || reduceTransparency,
            increasedContrast: contrast == .increased)
    }
}
