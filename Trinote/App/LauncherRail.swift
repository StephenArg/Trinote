import SwiftUI

/// Narrow icon strip down the left edge of the iPad layout, like Trilium desktop's launcher bar.
/// Picks what the sidebar shows; tapping the current section again hides or shows the sidebar.
struct LauncherRail: View {
    let selection: LauncherSection
    /// The sections on offer, in order (AI Chat only while available).
    var sections: [LauncherSection] = LauncherSection.allCases
    let isSidebarVisible: Bool
    let onSelect: (LauncherSection) -> Void
    let onToggleSidebar: () -> Void
    let onSettings: () -> Void
    /// Offers the notification bell (servers that keep notifications); the list opens in a popover beside it.
    var showsNotificationBell = false

    @Environment(AppState.self) private var appState
    @Environment(\.noteWorkspace) private var noteWorkspace
    @State private var isNotificationPanelShown = false

    static let width: CGFloat = 56

    var body: some View {
        VStack(spacing: 6) {
            railButton(
                systemImage: "sidebar.left",
                label: isSidebarVisible
                    ? String(localized: "Hide Sidebar", comment: "iPad launcher rail: hide the tree sidebar")
                    : String(localized: "Show Sidebar", comment: "iPad launcher rail: show the tree sidebar"),
                isSelected: false,
                action: onToggleSidebar
            )
            .padding(.bottom, 6)

            ForEach(sections) { section in
                railButton(
                    systemImage: section.icon,
                    label: section.title,
                    isSelected: isSidebarVisible && section == selection,
                    action: { onSelect(section) }
                )
            }

            Spacer(minLength: 0)

            if showsNotificationBell {
                notificationBell
            }

            railButton(
                systemImage: "gearshape.fill",
                label: String(localized: "Settings", comment: "Main tab"),
                isSelected: false,
                action: onSettings
            )
        }
        .padding(.vertical, 10)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(Color(.secondarySystemBackground).ignoresSafeArea())
    }

    private var notificationBell: some View {
        let store = appState.notificationCenter
        return railButton(
            label: String(localized: "Notifications", comment: "Main tab: Trilium's notification list"),
            isSelected: isNotificationPanelShown,
            action: { isNotificationPanelShown = true }
        ) {
            NotificationBellIcon(
                isSilent: store.isSilent,
                badgeText: store.badgeText,
                hasUnread: store.hasUnread,
                font: .system(size: 19, weight: .medium)
            )
        }
        .accessibilityValue(NotificationBellButton.accessibilityValue(
            pending: store.pendingCount, hasUnread: store.hasUnread, isSilent: store.isSilent
        ))
        .onChange(of: appState.pendingNotificationListOpen, initial: true) { _, pending in
            guard pending else { return }
            appState.pendingNotificationListOpen = false
            isNotificationPanelShown = true
        }
        .popover(isPresented: $isNotificationPanelShown, arrowEdge: .leading) {
            NavigationStack {
                NotificationPanelView()
            }
            .undoNoticeOverlay()
            .frame(idealWidth: 420, idealHeight: 640)
            .environment(appState)
            .environment(\.noteWorkspace, noteWorkspace)
        }
    }

    private func railButton(
        systemImage: String,
        label: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        railButton(label: label, isSelected: isSelected, action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .medium))
        }
    }

    private func railButton<Icon: View>(
        label: String,
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            icon()
                .frame(width: 42, height: 42)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
                }
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
