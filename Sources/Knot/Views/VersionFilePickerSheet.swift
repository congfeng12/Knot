import AppKit
import DesignSystem
import PlatformKit
import SwiftUI

/// 两步式版本文件选择：先选择本地项目，再从该项目目录选择要修改版本号的文件。
struct VersionFilePickerSheet: View {
    let projects: [ReleaseProjectMetadata]
    let initialProjectKey: String?
    let onSelect: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedKey = ""

    init(
        projects: [ReleaseProjectMetadata],
        initialProjectKey: String?,
        onSelect: @escaping (URL) -> Void
    ) {
        self.projects = projects
        self.initialProjectKey = initialProjectKey
        self.onSelect = onSelect
        _selectedKey = State(initialValue: initialProjectKey ?? "")
    }

    private var availableProjects: [ReleaseProjectMetadata] {
        projects.filter { project in
            guard let path = project.repositoryPath, !path.isEmpty else { return false }
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }
    }

    private var selectedProject: ReleaseProjectMetadata? {
        availableProjects.first { $0.key == selectedKey } ?? availableProjects.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            if availableProjects.isEmpty {
                Text(L10n.t("没有已加入的本地项目，请先选择本地项目文件夹。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                projectList
            }
            HStack(spacing: 8) {
                Button(L10n.t("选择其他本地项目…")) {
                    chooseOtherProjectAndFile()
                }
                .buttonStyle(KnotCapsuleButtonStyle(.secondary, size: .compact))
                Spacer(minLength: 0)
                Text(L10n.t("选择项目后再选择该项目的版本文件"))
                    .font(KnotTheme.Fonts.footnote)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            KnotDivider()
            footer
        }
        .padding(18)
        .frame(width: 600, height: 470)
        .knotSheetSurface()
        .onAppear {
            if !availableProjects.contains(where: { $0.key == selectedKey }) {
                selectedKey = availableProjects.first?.key ?? ""
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "folder")
                .font(KnotTheme.Fonts.sheetTitle)
                .foregroundStyle(KnotTheme.Colors.nimbleModified)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("选择本地项目与版本文件"))
                    .font(KnotTheme.Fonts.largeTitle)
                Text(L10n.t("先选择本地项目，再选择要修改版本号的文件；支持选择其他项目文件，后续会按文件后缀自动匹配格式。"))
                    .font(KnotTheme.Fonts.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var projectList: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(spacing: 4) {
                ForEach(availableProjects) { project in
                    Button {
                        selectedKey = project.key
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selectedKey == project.key ? "checkmark.circle.fill" : "folder")
                                .font(KnotTheme.Fonts.captionMedium)
                                .foregroundStyle(
                                    selectedKey == project.key
                                        ? KnotTheme.Colors.nimbleModified
                                        : .secondary
                                )
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: project.optionTitle)
                                    .font(KnotTheme.Fonts.bodyMedium)
                                    .foregroundStyle(KnotTheme.Colors.nimbleTextPrimary)
                                    .lineLimit(1)
                                if let path = project.repositoryPath {
                                    Text(verbatim: path)
                                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(path)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                                .fill(
                                    selectedKey == project.key
                                        ? KnotTheme.Colors.nimbleSelection
                                        : KnotTheme.Colors.nimbleCardBackground.opacity(0.55)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: KnotTheme.Radii.control, style: .continuous)
                                .strokeBorder(
                                    selectedKey == project.key
                                        ? KnotTheme.Colors.nimbleModified.opacity(0.5)
                                        : KnotTheme.Colors.nimbleDivider,
                                    lineWidth: selectedKey == project.key ? 1 : 0.6
                                )
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 250)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(L10n.t("取消")) {
                dismiss()
            }
            .buttonStyle(KnotCapsuleButtonStyle(.secondary))
            .keyboardShortcut(.cancelAction)

            Button(L10n.t("选择文件…")) {
                guard let root = selectedProject?.repositoryPath else { return }
                chooseFile(from: URL(fileURLWithPath: root))
            }
            .buttonStyle(KnotCapsuleButtonStyle(.primary))
            .keyboardShortcut(.defaultAction)
            .disabled(selectedProject == nil)
        }
    }

    private func chooseOtherProjectAndFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = L10n.t("选择本地项目文件夹")
        panel.prompt = L10n.t("选择项目")
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        chooseFile(from: directory)
    }

    private func chooseFile(from projectRoot: URL) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = projectRoot
        panel.message = L10n.tFormat("在项目 %@ 中选择版本文件", projectRoot.lastPathComponent)
        panel.prompt = L10n.t("选择")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onSelect(url)
        dismiss()
    }
}
