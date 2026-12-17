import AppKit
import SwiftUI

/// Photoshop mode's look: darker chrome than Lightroom mode, Photoshop's blue for selection,
/// compact rows. One place, so the whole mode can be restyled (or renamed) in one change.
enum PSLook {
    /// Photoshop's selection blue.
    static let accent = Color(red: 0.08, green: 0.45, blue: 0.90)
    static let accentNS = NSColor(srgbRed: 0.08, green: 0.45, blue: 0.90, alpha: 1)
    /// Bars: options bar, tool bar, tabs, status bar.
    static let bar = Color(white: 0.105)
    /// The deepest chrome (behind the tab strip, the start screen).
    static let deep = Color(white: 0.075)
    /// Docks behind the panel cards.
    static let dock = Color(white: 0.115)
    /// Panel cards in a Photoshop dock.
    static let card = Color(white: 0.155)
    /// The active document tab.
    static let tabActive = Color(white: 0.16)
    /// Hairlines between bars.
    static let line = Color.black.opacity(0.7)
    /// Photoshop's pasteboard: the grey around the canvas.
    static let pasteboard = NSColor(white: 0.145, alpha: 1)
    /// Checkerboard under transparent pixels.
    static let checkLight = NSColor(white: 1, alpha: 1)
    static let checkDark = NSColor(white: 0.8, alpha: 1)
    /// Checker square size in view points (constant on screen, as in Photoshop).
    static let checkSize: CGFloat = 8

    static let barHeight: CGFloat = 34
    static let tabHeight: CGFloat = 28
    static let statusHeight: CGFloat = 22
    static let toolBarWidth: CGFloat = 40

    /// Labels used for the modes in the UI (kept here and in `WorkspaceMode.label`).
    static let modeName = "Photoshop"
}

/// A small text button for the bars (compact, Photoshop-dark).
struct PSBarButton: View {
    let title: String
    var symbol: String?
    var help: String = ""
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11)) }
                if !title.isEmpty { Text(title).font(.system(size: 11)) }
            }
            .padding(.horizontal, 6).frame(height: 22)
            .background(hovering && !disabled ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.5) : Color.primary.opacity(0.9))
        .disabled(disabled)
        .onHover { hovering = $0 }
        .help(help)
    }
}
