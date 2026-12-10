import SwiftUI

/// The bell that opens Trilium's notification list: a count of notifications waiting for an answer (99+ past 99),
/// otherwise a dot while something is unread, and a crossed-out bell while this device is Silent.
struct NotificationBellButton: View {
    @Environment(AppState.self) private var appState
    let action: () -> Void

    var body: some View {
        let store = appState.notificationCenter
        Button(action: action) {
            NotificationBellIcon(
                isSilent: store.isSilent,
                badgeText: store.badgeText,
                hasUnread: store.hasUnread
            )
        }
        .accessibilityLabel(String(localized: "Notifications", comment: "Main tab: Trilium's notification list"))
        .accessibilityValue(Self.accessibilityValue(pending: store.pendingCount, hasUnread: store.hasUnread, isSilent: store.isSilent))
    }

    static func accessibilityValue(pending: Int, hasUnread: Bool, isSilent: Bool) -> String {
        var parts: [String] = []
        if pending > 0 {
            parts.append(String(localized: "\(pending) waiting", comment: "Accessibility: notifications that wait for an answer, on the bell"))
        } else if hasUnread {
            parts.append(String(localized: "Unread", comment: "Accessibility: the bell has unread notifications"))
        }
        if isSilent {
            parts.append(String(localized: "Silent", comment: "Notifications: silent mode (no banners on this device)"))
        }
        return parts.joined(separator: ", ")
    }
}

/// The bell's picture, shared by the tree's top bar and the iPad launcher rail.
struct NotificationBellIcon: View {
    let isSilent: Bool
    let badgeText: String?
    let hasUnread: Bool
    var font: Font = .body

    var body: some View {
        Image(systemName: isSilent ? "bell.slash" : "bell")
            .font(font)
            // Room for the badge inside the button's own frame, so a toolbar's glass doesn't clip it.
            .padding(.top, 4)
            .padding(.trailing, badgeText == nil ? 2 : 8)
            .overlay(alignment: .topTrailing) {
                if let badgeText {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Capsule().fill(Color.red))
                        .fixedSize()
                        .offset(x: badgeText.count > 1 ? 4 : 0, y: -1)
                } else if hasUnread {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                        .offset(x: -1, y: 3)
                }
            }
            .accessibilityHidden(true)
    }
}
