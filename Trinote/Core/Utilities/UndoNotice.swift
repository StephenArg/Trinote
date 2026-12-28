import Observation
import SwiftUI

/// A short message, usually with an Undo button, over whatever is on screen for ten seconds, as Trilium's toast about a task that
/// moved to its next date.
@Observable
@MainActor
final class UndoNoticeCenter {
    static let shared = UndoNoticeCenter()

    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let undo: (@MainActor () async -> Void)?
    }

    static let duration: Duration = .seconds(10)

    private(set) var notice: Notice?
    @ObservationIgnored private var timer: Task<Void, Never>?

    func show(title: String, message: String, undo: (@MainActor () async -> Void)?) {
        timer?.cancel()
        let notice = Notice(title: title, message: message, undo: undo)
        self.notice = notice
        timer = Task { [weak self] in
            try? await Task.sleep(for: Self.duration)
            guard !Task.isCancelled else { return }
            self?.dismiss(notice)
        }
    }

    func dismiss(_ notice: Notice) {
        guard self.notice?.id == notice.id else { return }
        timer?.cancel()
        self.notice = nil
    }
}

private struct UndoNoticeOverlay: ViewModifier {
    private var center: UndoNoticeCenter { .shared }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let notice = center.notice {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(notice.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(notice.message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        if let undo = notice.undo {
                            Button(String(localized: "Undo", comment: "Undo a change")) {
                                center.dismiss(notice)
                                Task { await undo() }
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 64)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityElement(children: .contain)
                    .id(notice.id)
                }
            }
            .animation(.snappy(duration: 0.25), value: center.notice?.id)
    }
}

extension View {
    /// Shows `UndoNoticeCenter`'s message here. A sheet covers the root's, so a sheet that undoes needs its own.
    func undoNoticeOverlay() -> some View { modifier(UndoNoticeOverlay()) }
}
