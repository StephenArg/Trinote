import SwiftUI

/// The end of every Settings category: writing to Trinote's maintainer from the app, and Trinote's pages on the web.
struct SupportSettingsSections: View {
    var body: some View {
        Section {
            NavigationLink {
                MaintainerChatView()
            } label: {
                SupportRowLabel(title: MaintainerChatView.title, systemImage: "text.bubble")
            }
        } header: {
            Text(String(localized: "Feedback", comment: "Settings section: writing to Trinote's maintainer"))
        } footer: {
            Text(String(
                localized: "Report a bug or suggest something. It goes privately to Trinote's maintainer, without an account, and anonymously unless you give a name.",
                comment: "Settings → Feedback footer"
            ))
        }

        Section {
            SupportLinkRow(
                title: "GitHub",
                detail: String(localized: "Source code and releases", comment: "Settings → Links: what Trinote's GitHub page has"),
                systemImage: "chevron.left.forwardslash.chevron.right",
                url: Support.gitHub
            )
            SupportLinkRow(
                title: "Discord",
                detail: String(localized: "Talk about Trinote and what comes next", comment: "Settings → Links: what Trinote's Discord server is for"),
                systemImage: "bubble.left.and.bubble.right",
                url: Support.discord
            )
            SupportLinkRow(
                title: "Buy Me a Coffee",
                detail: String(localized: "Support Trinote's development", comment: "Settings → Links: what the Buy Me a Coffee page is for"),
                systemImage: "cup.and.saucer",
                url: Support.buyMeACoffee
            )
        } header: {
            Text(String(localized: "Links", comment: "Settings section: Trinote's pages on the web"))
        }
    }
}

/// The public places to write to, for when the chat can't be used.
struct PublicSupportSection: View {
    var body: some View {
        Section {
            SupportLinkRow(title: "Discord", systemImage: "bubble.left.and.bubble.right", url: Support.discord)
            SupportLinkRow(title: "GitHub Issues", systemImage: "ladybug", url: Support.issues)
        } footer: {
            Text(String(localized: "Anyone can read what you post there. Both need an account.", comment: "Feedback chat not available: about Discord and GitHub Issues"))
        }
    }
}

/// A row that opens a web page. The titles are names, the same in every language.
struct SupportLinkRow: View {
    let title: String
    var detail: String?
    let systemImage: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack {
                SupportRowLabel(title: title, detail: detail, systemImage: systemImage)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        // Otherwise the whole row takes the accent color.
        .foregroundStyle(.primary)
    }
}

private struct SupportRowLabel: View {
    let title: String
    var detail: String?
    let systemImage: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(Color.primary)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
        }
    }
}
