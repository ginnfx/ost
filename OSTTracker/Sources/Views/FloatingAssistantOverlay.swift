import SwiftUI

/// The floating listening-assistant button and its pop-up panel, shared by
/// the macOS and iOS roots. Callers position it with padding.
struct FloatingAssistantOverlay: View {
    let store: AppStore
    @Binding var isOpen: Bool
    let panelWidth: CGFloat
    let panelHeight: CGFloat
    var compact = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let spring = Animation.spring(response: 0.32, dampingFraction: 0.86)

    var body: some View {
        VStack(spacing: 10) {
            if isOpen {
                ListeningAssistantView(store: store, onClose: { withAnimation(Self.spring) { isOpen = false } }, compact: compact)
                    .frame(maxWidth: panelWidth)
                    .frame(height: panelHeight)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 18))
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.separator, lineWidth: 1))
                    .shadow(color: .black.opacity(0.35), radius: 26, y: 9)
                    .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
            }
            Button {
                withAnimation(Self.spring) { isOpen.toggle() }
            } label: {
                Image(systemName: isOpen ? "xmark" : "waveform.and.magnifyingglass")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Theme.accent, in: Circle())
                    .shadow(color: Theme.accent.opacity(0.35), radius: 12, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isOpen ? "Close assistant" : "Open listening assistant")
            .help("Listening assistant")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .animation(reduceMotion ? nil : Self.spring, value: isOpen)
    }
}

extension View {
    /// Lets the last row scroll clear of the floating assistant button.
    func assistantClearance() -> some View {
        #if os(iOS)
        contentMargins(.bottom, 80, for: .scrollContent)
        #else
        self
        #endif
    }
}
