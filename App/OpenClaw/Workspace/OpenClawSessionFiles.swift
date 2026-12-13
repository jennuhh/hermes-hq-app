import SwiftUI
import UIKit

extension OpenClawSessionWorkspaceModel {
    enum FileScope: Hashable { case workspace, touched }

    struct SessionFileEntry: Identifiable, Hashable {
        var id: String { path }
        /// The gateway's exact path is the handle for get/set. Only the display path is shortened.
        let path: String
        let displayPath: String
        let name: String
        let isDirectory: Bool
        let missing: Bool
        let activity: String?
        let size: Int?

        init?(_ item: JSONValue) {
            guard let path = item["path"]?.string, !path.isEmpty else { return nil }
            self.path = path
            displayPath = RosterText.trimmed(item["workspacePath"]) ?? path
            name = RosterText.trimmed(item["name"]) ?? (path as NSString).lastPathComponent
            let kind = item["kind"]?.string?.lowercased()
            isDirectory = kind == "directory" || item["isDirectory"]?.bool == true
            missing = item["missing"]?.bool == true
            size = item["size"]?.int
            switch item["sessionKind"]?.string ?? kind {
            case "modified": activity = "Modified"
            case "created": activity = "Created"
            case "read": activity = "Read"
            case "mixed": activity = "Read and modified"
            default: activity = item["touched"]?.bool == true || item["source"]?.string == "touched" ? "Touched" : nil
            }
        }
    }

    struct OpenFileEditor: Identifiable {
        var id: String { path }
        let path: String
        var content: String
        var savedContent: String
        var hash: String?
        let image: CGImage?
        let binary: Bool
        var isDirty: Bool { content != savedContent }
        var editable: Bool { !binary && hash != nil }
    }

    var searchQuery: String { fileSearch.trimmingCharacters(in: .whitespacesAndNewlines) }
    var browsing: Bool { fileScope == .workspace && browserFiles != nil }
    var visibleFiles: [SessionFileEntry] {
        if browsing { return browserFiles ?? [] }
        let query = searchQuery
        return query.isEmpty ? sessionFiles : sessionFiles.filter { $0.displayPath.localizedCaseInsensitiveContains(query) }
    }
    var canRevealWorkspace: Bool { supports("sessions.files.reveal", scope: "operator.admin") }

    func browse(_ path: String) {
        folderPath = path
        fileSearch = ""
        fileScope = .workspace
    }

    func loadFiles() async throws {
        let token = currentRead
        var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        if fileScope == .workspace && !searchQuery.isEmpty {
            params["search"] = .string(searchQuery)
        } else if !folderPath.isEmpty {
            params["path"] = .string(folderPath)
        }
        let res = try await client.openClawNativeRequest("sessions.files.list", params: .object(params), timeout: .seconds(15))
        guard !Task.isCancelled, currentRead == token else { return }
        let browser = res["browser"]
        if browser == nil && !folderPath.isEmpty && searchQuery.isEmpty {
            throw RPCError(code: -32000, message: "This folder is no longer available. Go back to its parent folder.", data: nil)
        }
        sessionFiles = (res["files"]?.array ?? res["entries"]?.array ?? []).compactMap(SessionFileEntry.init)
        browserFiles = browser?["entries"]?.array?.compactMap(SessionFileEntry.init)
        fileListTruncated = browser?["truncated"]?.bool == true
    }

    func openSessionFile(_ entry: SessionFileEntry, inSheet: Bool) async {
        guard !busy, !saving, !entry.missing, openFile?.isDirty != true else { return }
        if entry.isDirectory {
            browse(entry.path)
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        fileError = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.files.get", params: .object([
                "sessionKey": .string(sessionKey), "path": .string(entry.path)
            ]), timeout: .seconds(15))
            let file = res["file"] ?? res
            let encoding = (file["contentEncoding"]?.string ?? file["encoding"]?.string ?? "utf8").lowercased()
            let preview = file["previewKind"]?.string
            let content = file["content"]?.string
            let isText = (preview == nil || preview == "text") && ["utf8", "utf-8"].contains(encoding)
                && content != nil && file["missing"]?.bool != true
            var image: CGImage?
            if preview == "image", encoding == "base64", let content {
                image = await Self.previewImage(content)
            }
            guard !Task.isCancelled, tab == .files else { return }
            let text = isText ? (content ?? "") : ""
            // No hash means the gateway has made this a read-only preview.
            let canEdit = isText && supports("sessions.files.set", scope: "operator.admin") && file["truncated"]?.bool != true
            let hash = canEdit ? RosterText.trimmed(file["hash"] ?? res["hash"]) : nil
            openFile = OpenFileEditor(path: entry.path, content: text, savedContent: text, hash: hash, image: image, binary: !isText)
            showFileSheet = inSheet
        } catch {
            if tab == .files { errorMessage = OpenClawErrors.message(for: error) }
        }
    }

    @concurrent private static func previewImage(_ base64: String) async -> CGImage? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        return PhotoNormalizer.thumbnail(data, maxPixel: 2048)
    }

    func saveOpenFile() async {
        guard !saving, let editor = openFile, editor.editable, editor.isDirty, let hash = editor.hash,
              supports("sessions.files.set", scope: "operator.admin") else { return }
        saving = true
        fileError = nil
        defer { saving = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.files.set", params: .object([
                "sessionKey": .string(sessionKey),
                "path": .string(editor.path),
                "content": .string(editor.content),
                "expectedHash": .string(hash)
            ]), timeout: .seconds(20))
            guard openFile?.path == editor.path else { return }
            guard let newHash = RosterText.trimmed(res["file"]?["hash"] ?? res["hash"]) else {
                fileError = "The gateway didn’t confirm the save. Copy your changes and reopen the file to check."
                return
            }
            openFile?.hash = newHash
            openFile?.savedContent = editor.content
            noticeMessage = "Saved \((editor.path as NSString).lastPathComponent)."
            showFileSheet = false
            if tab == .files { await loadCurrentTab() }
        } catch {
            fileError = OpenClawErrors.isConflict(error)
                ? "The file changed on the gateway. Copy your edits and reopen the file to see the latest version."
                : OpenClawErrors.message(for: error)
        }
    }

    func revealWorkspaceOnHost() async {
        guard !busy, canRevealWorkspace else { return }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            let reply = try await client.openClawNativeRequest("sessions.files.reveal", params: .object([
                "key": .string(sessionKey)
            ]), timeout: .seconds(15))
            guard reply["ok"]?.bool == true else {
                errorMessage = RosterText.trimmed(reply["error"]) ?? "The gateway couldn’t open the workspace."
                return
            }
            noticeMessage = "Opened the workspace on the gateway host."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawSessionFilesTab: View {
    @Bindable var model: OpenClawSessionWorkspaceModel
    var wide: Bool

    var body: some View {
        if wide {
            HStack(alignment: .top, spacing: dp(14)) {
                listColumn.frame(width: dp(270))
                editorColumn
            }
        } else {
            listColumn
        }
    }

    private var listColumn: some View {
        let files = model.visibleFiles
        return OCSection("Session workspace", count: model.loading || model.readError != nil ? nil : files.count) {
            if model.browserFiles != nil {
                OCSeg("Files", options: [("Workspace", .workspace), ("Touched", .touched)], selection: $model.fileScope, fills: true)
                    .accessibilityIdentifier("openclaw.session-tools.file-scope")
            }
            OCSearchField(model.browsing ? "Search workspace…" : "Filter files…", text: $model.fileSearch)
                .accessibilityIdentifier("openclaw.session-tools.file-search")
            if model.fileScope == .workspace && !model.folderPath.isEmpty && model.searchQuery.isEmpty {
                HStack(spacing: dp(8)) {
                    Button { model.browse("") } label: { Image(systemName: "house") }
                        .ocButton(iconOnly: true)
                        .accessibilityLabel("Workspace root")
                    Button {
                        model.browse((model.folderPath as NSString).deletingLastPathComponent)
                    } label: {
                        Label(model.folderPath, systemImage: "chevron.backward")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .ocButton(.ghost)
                    .accessibilityLabel("Up one folder from \(model.folderPath)")
                }
            }
            if !model.loading && model.readError == nil {
                if files.isEmpty {
                    OCCard {
                        OCEmpty(emptyCopy, systemImage: model.searchQuery.isEmpty ? "folder" : "magnifyingglass")
                    }
                } else {
                    OCRows {
                        ForEach(files) { file in fileRow(file) }
                    }
                }
                if model.browsing && model.fileListTruncated {
                    OCHint("Only the first matches are shown. Narrow your search to find more files.")
                }
            }
            if !wide && model.canRevealWorkspace {
                Button { Task { await model.revealWorkspaceOnHost() } } label: {
                    Label("Reveal Workspace on Host", systemImage: "desktopcomputer")
                }
                .ocButton(fullWidth: true)
                .disabled(model.busy)
            }
        }
    }

    private var emptyCopy: String {
        if !model.searchQuery.isEmpty { return "No matching files." }
        return model.browsing ? "This folder is empty." : "No files touched in this session."
    }

    private func fileRow(_ file: OpenClawSessionWorkspaceModel.SessionFileEntry) -> some View {
        let selected = wide && model.openFile?.path == file.path
        let label = model.browsing && model.searchQuery.isEmpty ? file.name : file.displayPath
        let size = file.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let detail = file.missing ? "Missing" : [file.activity, size].compactMap { $0 }.joined(separator: " · ")
        return Button {
            Task { await model.openSessionFile(file, inSheet: !wide) }
        } label: {
            HStack(spacing: dp(10)) {
                Image(systemName: file.isDirectory ? "folder" : "doc")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(file.activity == nil ? Color.hqLabel2 : OCColor.accentText)
                    .frame(width: dp(20))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(label)
                        .font(OCLook.mono)
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !detail.isEmpty {
                        Text(detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if file.isDirectory {
                    Image(systemName: "chevron.forward")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, dp(14))
            .padding(.vertical, dp(8))
            .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 32 : 44), alignment: .leading)
            .background(selected ? OCColor.pressed : Color.clear)
            .contentShape(Rectangle())
        }
        .ocPress()
        .disabled(file.missing || model.busy || model.saving)
        .accessibilityLabel(file.isDirectory ? "Folder, \(label)" : label)
        .accessibilityValue(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var editorColumn: some View {
        if let editor = model.openFile {
            OCCard(spacing: 10) {
                HStack(spacing: dp(8)) {
                    Text(editor.path)
                        .font(OCLook.mono)
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if editor.editable {
                        Button("Edit") { model.showFileSheet = true }.ocButton(.primary).disabled(model.saving || model.busy)
                    }
                    Button { model.openFile = nil } label: { Image(systemName: "xmark") }
                        .ocButton(iconOnly: true)
                        .accessibilityLabel("Close preview")
                }
                OpenClawSessionFilePreview(file: editor)
                    .id(editor.path)
                    .frame(minHeight: dp(360), maxHeight: dp(620))
            }
        } else {
            OCCard { OCEmpty("No file open", message: "Choose a file to preview it here.", systemImage: "doc.text") }
        }
    }
}

private struct OpenClawSessionFilePreview: View {
    let file: OpenClawSessionWorkspaceModel.OpenFileEditor

    var body: some View {
        if let image = file.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .accessibilityLabel((file.path as NSString).lastPathComponent)
        } else if file.binary {
            OCEmpty("Preview unavailable", message: "This file can’t be displayed inline.", systemImage: "doc")
        } else {
            if !file.editable { OCHint("Read-only preview") }
            ScrollView {
                Text(file.content)
                    .font(Font.hqSystem(.footnote, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(dp(10))
            }
            .ocCardBack(.control, fill: OCColor.inset)
        }
    }
}

/// Edits always have an explicit Save or Discard, including from a wide preview pane.
struct OpenClawSessionFileSheet: View {
    @Bindable var model: OpenClawSessionWorkspaceModel
    @State private var confirmingDiscard = false

    var body: some View {
        NavigationStack {
            if let file = model.openFile {
                VStack(alignment: .leading, spacing: dp(10)) {
                    if let error = model.fileError {
                        OCNotice(error, tone: .bad)
                        Button("Copy Edits") {
                            UIPasteboard.general.string = file.content
                            HQToast.copied()
                        }
                        .ocButton()
                    }
                    if file.editable {
                        TextEditor(text: Binding(
                            get: { model.openFile?.content ?? "" },
                            set: { model.openFile?.content = $0 }
                        ))
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .foregroundStyle(Color.hqLabel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .scrollContentBackground(.hidden)
                        .padding(dp(8))
                        .ocCardBack(.control, fill: OCColor.inset)
                        .disabled(model.saving)
                        .accessibilityLabel("File text")
                    } else {
                        OpenClawSessionFilePreview(file: file)
                    }
                }
                .padding(dp(12))
                .background(OCColor.page.ignoresSafeArea())
                .navigationTitle((file.path as NSString).lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .interactiveDismissDisabled(file.isDirty || model.saving)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            if file.isDirty { confirmingDiscard = true }
                            else { model.showFileSheet = false }
                        }.disabled(model.saving)
                    }
                    if file.editable {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(model.saving ? "Saving…" : "Save") { Task { await model.saveOpenFile() } }
                                .keyboardShortcut("s", modifiers: .command)
                                .disabled(model.saving || !file.isDirty)
                        }
                    }
                }
                .confirmationDialog("Discard unsaved changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                    Button("Discard Changes", role: .destructive) {
                        model.openFile?.content = file.savedContent
                        model.fileError = nil
                        model.showFileSheet = false
                    }
                }
            }
        }
        .tint(OCColor.accentText)
    }
}
