// Small shared actions on a track: copying its name, opening its link, and
// Command-F for search on the Mac.

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

nonisolated enum TrackText {
    static func line(title: String, source: String?) -> String {
        guard let source, !source.isEmpty else { return title }
        return "\(title) — \(source)"
    }

    /// Links can arrive through cloud sync, so only web addresses are opened.
    static func webURL(_ link: String?) -> URL? {
        guard let link = link?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: link),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return url
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

extension View {
    /// Command-F moves to the search field (Mac only).
    func findShortcut(_ focused: FocusState<Bool>.Binding) -> some View {
        background {
            #if os(macOS)
            Button("Find") { focused.wrappedValue = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
            #endif
        }
    }
}
