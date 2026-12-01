import SwiftUI

/// Nimble-style preferences window: 144pt settings sidebar + card-based panes,
/// 800x600 like Nimble 0.0.49. Only the panes that map to working Knot features
/// are functional; the rest are present for layout parity.
struct SettingsView: View {
    @EnvironmentObject private var appModel: AppModel
    @State private var pane: SettingsPane = .appearance

    var body: some View {
        HStack(spacing: 0) {
            settingsSidebar
                .frame(width: 144)
            Rectangle()
                .fill(Color.black.opacity(0.08))
                .frame(width: 1)
            ScrollView {
                paneContent
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(red: 0.961, green: 0.961, blue: 0.965))
        }
        .frame(width: 800, height: 520)
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 10) {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left")
                        Image(systemName: "chevron.right")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.tertiary)

                    Text(pane.title)
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Sidebar

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsPane.allCases) { item in
                        Button {
                            pane = item
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 12, weight: .regular))
                                    .frame(width: 16)
                                Text(item.title)
                                    .font(.system(size: 12))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .contentShape(Rectangle())
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(pane == item ? Color(red: 0.0, green: 0.36, blue: 1.0) : Color.clear)
                            )
                            .foregroundStyle(pane == item ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 8)
                    }
                }
                .padding(.vertical, 10)
            }
        }
        .background(Color(red: 0.961, green: 0.961, blue: 0.965))
    }

    // MARK: - Panes

    @ViewBuilder
    private var paneContent: some View {
        switch pane {
        case .appearance:
            appearancePane
        case .about:
            aboutPane
        default:
            placeholderPane
        }
    }

    private var appearancePane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Window") {
                SettingsCard(
                    "Show app icons in the top bar",
                    description: "Display the repository's app icon beside its name in the window toolbar."
                )
                SettingsCard(
                    "Hide commit box",
                    description: "Commit straight from the quick action menu or hide the composer for a cleaner window.",
                    isOn: $hideCommitBox
                )
                SettingsCard(
                    "High density",
                    description: "Tighter rows in the sidebar, the changes list, and History, so more fits on screen."
                )
                SettingsCard(
                    "Tooltips",
                    description: "Show a hint when you hover over a button or a truncated label."
                )
                SettingsCard(
                    "Confetti",
                    description: "Give yourself a pat on the back when you commit."
                )
            }

            settingsSection("Sidebar and changes") {
                SettingsCard(
                    "Show branch icon",
                    description: "Show a branch icon next to branches that are not checked out."
                )
                SettingsCard(
                    "Show folders in changes",
                    description: "Group the changes list into folders, like the Finder."
                )
                SettingsCard(
                    "Hide file paths",
                    description: "Show only the file name in the changes list."
                )
            }

            settingsSection("Diff and History") {
                SettingsCard(
                    "Syntax highlighting",
                    description: "Colour the code in diffs by language.",
                    isOn: $syntaxHighlighting
                )
                SettingsCard(
                    "Wrap long lines in diffs",
                    description: "Wrap lines wider than the diff pane onto the next line."
                )
                SettingsCard(
                    "Show whole file in diffs",
                    description: "Show the file's entire contents around each change.",
                    isOn: $showWholeFileDefault
                )
                SettingsCard(
                    "Side by side diffs",
                    description: "Show the old file on the left and the new file on the right.",
                    isOn: $sideBySideDefault
                )
                SettingsCard(
                    "Hide commit author",
                    description: "Hide who made each commit in History, leaving more room for the message."
                )
                SettingsCard(
                    "Show checkpoints",
                    description: "Show checkpoint commits in History."
                )
            }
        }
    }

    private var aboutPane: some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsSection("Knot") {
                SettingsCard("Version", description: "0.2.0 · native macOS Git client")
                SettingsCard("Git", description: appModel.gitVersion.isEmpty ? "system git" : appModel.gitVersion)
                SettingsCard("Repository", description: "github.com/congfeng12/Knot")
            }
        }
    }

    private var placeholderPane: some View {
        VStack(spacing: 10) {
            Image(systemName: pane.systemImage)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text(pane.title)
                .font(.system(size: 14, weight: .semibold))
            Text("This pane is not wired up yet.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 160)
    }

    private func settingsSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 8) {
                content()
            }
        }
    }

    // MARK: - Stored settings

    @AppStorage("settings.syntaxHighlighting") private var syntaxHighlighting = true
    @AppStorage("settings.hideCommitBox") private var hideCommitBox = false
    @AppStorage("settings.showWholeFile") private var showWholeFileDefault = false
    @AppStorage("settings.sideBySide") private var sideBySideDefault = false
}

// MARK: - Panes

private enum SettingsPane: String, CaseIterable, Identifiable {
    case appearance, behaviour, shortcuts, quickCommit, author, ai, icloud, integrations, diagnostics, license, feedback, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appearance: return "Appearance"
        case .behaviour: return "Behaviour"
        case .shortcuts: return "Shortcuts"
        case .quickCommit: return "Quick co…"
        case .author: return "Author"
        case .ai: return "Knot AI"
        case .icloud: return "iCloud"
        case .integrations: return "Integrations"
        case .diagnostics: return "Diagnostics"
        case .license: return "License key"
        case .feedback: return "Feedback"
        case .about: return "About"
        }
    }

    var systemImage: String {
        switch self {
        case .appearance: return "paintpalette"
        case .behaviour: return "briefcase"
        case .shortcuts: return "command"
        case .quickCommit: return "sparkles"
        case .author: return "person.crop.circle"
        case .ai: return "wand.and.stars"
        case .icloud: return "cloud"
        case .integrations: return "arrow.left.arrow.right"
        case .diagnostics: return "stethoscope"
        case .license: return "key"
        case .feedback: return "bubble.left"
        case .about: return "info.circle"
        }
    }
}

// MARK: - Card

private struct SettingsCard: View {
    let title: String
    let description: String
    var isOn: Binding<Bool>?

    init(_ title: String, description: String, isOn: Binding<Bool>? = nil) {
        self.title = title
        self.description = description
        self.isOn = isOn
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let isOn {
                SettingsCheckbox(isOn: isOn.wrappedValue) {
                    isOn.wrappedValue.toggle()
                }
            } else {
                SettingsCheckbox(isOn: false, enabled: false) {}
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isOn == nil ? .secondary : .primary)
                Text(description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SettingsCheckbox: View {
    let isOn: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isOn ? Color(red: 0, green: 0.36, blue: 1) : Color(red: 0.90, green: 0.90, blue: 0.91))
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 16, height: 16)
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
