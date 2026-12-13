// Schema-driven OpenClaw config section editor, laid out from the look kit (OpenClawLookKit.swift):
// one card of rows with the help under each name. Switches, choices, number steppers, text and secret fields
// (redacted-safe: blank keeps the stored secret) and lists of text (auto `replacePaths` when a list shrinks) save as
// they change; nested groups are header rows with their settings indented under them; `null` resets to the default;
// `config.schema.lookup` gives the reload impact.

import SwiftUI
import UIKit

struct OpenClawConfigSectionSheet: View {
    @Bindable var model: OpenClawConfigModel
    let path: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OCPage {
                OpenClawConfigNodeEditor(model: model, path: path, showsErrors: true)
            }
            .navigationTitle(OpenClawConfigNodeEditor.title(of: path, in: model))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// One setting (or group of settings) of a section, as the editor draws it.
struct OpenClawConfigField: Identifiable {
    enum Kind { case group, toggle, choice, number, text, list, opaque }

    /// The dotted path.
    var id: String
    var path: [String]
    var schema: JSONValue
    var title: String
    var help: String
    var kind: Kind
    var integer: Bool
    var enumOptions: [String]
    var advanced: Bool
    var sensitive: Bool
    var placeholder: String?
    var order: Int
    /// How far under the section it sits (0 = the section's own settings).
    var depth: Int
}

/// A section's settings. It does not scroll on its own: the sheet (phone) or the page's right column (wide) holds it.
struct OpenClawConfigNodeEditor: View {
    @Bindable var model: OpenClawConfigModel
    let path: [String]
    /// The sheet shows a failed save itself; in the page's column the page's banner does.
    var showsErrors = true

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var reloadKind: String?
    @State private var showAdvancedFields = false
    @State private var flippedGroups: Set<String> = []
    @State private var envRevealed = false

    private static let maxDepth = 6

    private var wide: Bool { sizeClass == .regular }
    private var dotPath: String { path.joined(separator: ".") }
    private var canWrite: Bool { model.canWriteForm }

    private var sectionSchema: JSONValue { Self.schema(at: path, in: model) }

    static func schema(at path: [String], in model: OpenClawConfigModel) -> JSONValue {
        var cur: JSONValue = model.rootSchema
        for seg in path {
            if let props = cur["properties"]?.object, let next = props[seg] {
                cur = next
            } else if let add = cur["additionalProperties"], add.object != nil {
                cur = add
            } else {
                return .object([:])
            }
        }
        return cur
    }

    static func title(of path: [String], in model: OpenClawConfigModel) -> String {
        let dot = path.joined(separator: ".")
        if path.count == 1, let key = path.first, let label = OpenClawConfigWebLayout.labels[key] { return label }
        let hint = OpenClawConfigSchemaSupport.hint(for: dot, in: model.uiHints)
        return hint.label ?? RosterText.trimmed(schema(at: path, in: model)["title"]) ?? (path.last?.capitalized ?? "Settings")
    }

    private var sectionTitle: String { Self.title(of: path, in: model) }

    private var sectionHelp: String {
        let hint = OpenClawConfigSchemaSupport.hint(for: dotPath, in: model.uiHints)
        return hint.help ?? RosterText.trimmed(sectionSchema["description"]) ?? ""
    }

    private var hasDeclaredFields: Bool {
        !(sectionSchema["properties"]?.object ?? [:]).isEmpty
    }

    // MARK: Rows

    private func fields(of schema: JSONValue, at base: [String], depth: Int) -> [OpenClawConfigField] {
        let props = schema["properties"]?.object ?? [:]
        return props.keys.sorted().map { key -> OpenClawConfigField in
            let sub = props[key] ?? .object([:])
            let subPath = base + [key]
            let dot = subPath.joined(separator: ".")
            let hint = OpenClawConfigSchemaSupport.hint(for: dot, in: model.uiHints)
            let type = Self.primaryType(of: sub)
            let options = Self.enumValues(of: sub)
            let kind: OpenClawConfigField.Kind
            if type == "boolean" {
                kind = .toggle
            } else if type == "object" {
                kind = sub["properties"]?.object != nil && depth < Self.maxDepth ? .group : .opaque
            } else if type == "array" {
                kind = .list
            } else if !options.isEmpty {
                kind = .choice
            } else if type == "integer" || type == "number" {
                kind = .number
            } else {
                kind = .text
            }
            return OpenClawConfigField(
                id: dot,
                path: subPath,
                schema: sub,
                title: hint.label ?? RosterText.trimmed(sub["title"]) ?? key,
                help: hint.help ?? RosterText.trimmed(sub["description"]) ?? "",
                kind: kind,
                integer: type == "integer",
                enumOptions: options,
                advanced: hint.advanced,
                sensitive: hint.sensitive,
                placeholder: hint.placeholder,
                order: hint.order ?? 999,
                depth: depth
            )
        }
        .filter { showAdvancedFields || !$0.advanced }
        .sorted { ($0.order, $0.title) < ($1.order, $1.title) }
    }

    /// A group starts open when the section has only a few of them, as the web page draws it.
    private func isOpen(_ field: OpenClawConfigField, fewGroups: Bool) -> Bool {
        let startsOpen = field.depth == 0 && fewGroups
        return startsOpen != flippedGroups.contains(field.id)
    }

    /// Every row to draw, top to bottom: a group's settings follow its header while it is open.
    private var rows: [OpenClawConfigField] {
        let top = fields(of: sectionSchema, at: path, depth: 0)
        let fewGroups = top.filter { $0.kind == .group }.count <= 4
        var out: [OpenClawConfigField] = []
        func add(_ list: [OpenClawConfigField]) {
            for field in list {
                out.append(field)
                if field.kind == .group, isOpen(field, fewGroups: fewGroups) {
                    add(fields(of: field.schema, at: field.path, depth: field.depth + 1))
                }
            }
        }
        add(top)
        return out
    }

    private var fewTopGroups: Bool {
        fields(of: sectionSchema, at: path, depth: 0).filter { $0.kind == .group }.count <= 4
    }

    // MARK: Body

    var body: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            header
            if showsErrors && model.isDirty {
                OCNotice("Save or discard your raw edits before changing settings here.", tone: .warn)
            }
            if showsErrors, let err = model.errorMessage {
                OCNotice(err, tone: .bad)
            }
            if hasDeclaredFields {
                advancedRow
                fieldsCard
            } else {
                fallback
            }
            resetButton
        }
        .task(id: dotPath) {
            if let res = try? await model.client.openClawNativeRequest(
                "config.schema.lookup",
                params: .object(["path": .string(dotPath)]),
                timeout: .seconds(10)
            ) {
                reloadKind = RosterText.trimmed(res["reloadKind"])
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .center, spacing: dp(8)) {
                OCLabel(sectionTitle)
                Spacer(minLength: 0)
                if wide && (canWrite || model.saving) {
                    OCHint(model.saving ? "Saving…" : "Changes save as you make them")
                }
                if path.first == "env" { envPeekButton }
                reloadChip
            }
            if !sectionHelp.isEmpty { OCHint(sectionHelp) }
        }
    }

    @ViewBuilder private var reloadChip: some View {
        if let reloadKind {
            if reloadKind == "restart" {
                OCChip("Gateway restart", tone: .warn, systemImage: "arrow.clockwise")
                    .accessibilityLabel("Reload impact: gateway restart")
            } else if reloadKind == "hot" {
                OCChip("Hot reload", tone: .ok, systemImage: "arrow.clockwise")
                    .accessibilityLabel("Reload impact: hot reload")
            } else {
                OCChip(reloadKind.capitalized)
                    .accessibilityLabel("Reload impact: \(reloadKind)")
            }
        }
    }

    private var envPeekButton: some View {
        Button {
            envRevealed.toggle()
        } label: {
            Label(envRevealed ? "Hide env values" : "Reveal env values", systemImage: envRevealed ? "eye.slash" : "eye")
                .labelStyle(.iconOnly)
        }
        .ocButton(.secondary, iconOnly: true)
        .accessibilityLabel(envRevealed ? "Hide env values" : "Reveal env values")
    }

    private var advancedRow: some View {
        HStack(alignment: .center, spacing: dp(8)) {
            OCLabel("Advanced settings")
            Spacer(minLength: 0)
            Toggle(isOn: $showAdvancedFields) {
                OCHint("Show advanced fields")
            }
            .ocSwitch()
            .fixedSize()
        }
    }

    @ViewBuilder private var fieldsCard: some View {
        let list = rows
        if list.isEmpty {
            OCCard { OCHint("Only advanced fields here. Turn on Show advanced fields to see them.") }
        } else {
            let fewGroups = fewTopGroups
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { index, field in
                    if index > 0 { OCDivider().padding(.leading, dp(16)) }
                    row(field, fewGroups: fewGroups)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .ocCardBack()
        }
    }

    @ViewBuilder private var resetButton: some View {
        if model.isAdmin && model.valid && OpenClawConfigSchemaSupport.value(at: path, in: model.effectiveConfig) != nil {
            Button("Reset \(sectionTitle) to gateway default") {
                Task {
                    _ = await model.patchPath(path, value: .null, note: "config: reset \(dotPath)")
                }
            }
            .ocButton(.danger)
            .disabled(!canWrite)
            .frame(maxWidth: .infinity, alignment: wide ? .trailing : .center)
        }
    }

    // MARK: A section with no declared fields

    @ViewBuilder private var fallback: some View {
        let current = OpenClawConfigSchemaSupport.value(at: path, in: model.effectiveConfig)
        if let current, !current.isNull {
            OCCode(path.first == "env" && !envRevealed ? Self.masked(current) : Self.pretty(current))
            OCHint("The form has no fields for this section. Use Raw to edit it.")
        } else {
            OCCard { OCHint("No structured properties declared here. Use Raw to edit map keys directly.") }
        }
        Button("Open Raw editor") {
            model.mode = .raw
            model.activeSectionKey = nil
        }
        .ocButton()
    }

    private static func pretty(_ value: JSONValue) -> String {
        guard let data = try? value.encoded() else { return "" }
        if let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]) {
            return String(decoding: out, as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The names with every value hidden.
    private static func masked(_ value: JSONValue) -> String {
        guard let object = value.object else { return "••••••••" }
        return object.keys.sorted().map { key in
            let inner = object[key]
            if let nested = inner?.object { return "\(key): { \(nested.count) hidden }" }
            return "\(key): ••••••••"
        }
        .joined(separator: "\n")
    }

    // MARK: One row

    @ViewBuilder private func row(_ field: OpenClawConfigField, fewGroups: Bool) -> some View {
        let current = OpenClawConfigSchemaSupport.value(at: field.path, in: model.effectiveConfig)
        switch Self.drawnKind(of: field, current: current) {
        case .group:
            groupRow(field, open: isOpen(field, fewGroups: fewGroups))
        case .toggle:
            toggleRow(field, current: current)
        case .choice:
            choiceRow(field, current: current).contextMenu { resetMenu(field, current: current) }
        case .number:
            // The menu sits on the names, not the field: a long press in a field belongs to its text.
            numberRow(field, current: current)
        case .text:
            textRow(field, current: current)
        case .list:
            listRow(field, current: current).contextMenu { resetMenu(field, current: current) }
        case .opaque:
            opaqueRow(field, current: current)
        }
    }

    /// What the row can safely be: a value the control could not hold (a list of objects, a map where text is
    /// declared) is shown, not edited, so a save never flattens it.
    private static func drawnKind(of field: OpenClawConfigField, current: JSONValue?) -> OpenClawConfigField.Kind {
        switch field.kind {
        case .list:
            if let items = current?.array, items.contains(where: { $0.string == nil }) { return .opaque }
            if let current, !current.isNull, current.array == nil { return .opaque }
            return .list
        case .text, .number, .choice:
            if let current, current.object != nil || current.array != nil { return .opaque }
            return field.kind
        default:
            return field.kind
        }
    }

    @ViewBuilder private func resetMenu(_ field: OpenClawConfigField, current: JSONValue?) -> some View {
        if canWrite, let current, !current.isNull {
            Button("Reset to default", systemImage: "arrow.uturn.backward", role: .destructive) {
                save(field, .null)
            }
        }
    }

    private func save(_ field: OpenClawConfigField, _ value: JSONValue, replacePaths: [String] = [], note: String? = nil) {
        let dot = field.id
        let line = note ?? (value.isNull ? "config: reset \(dot)" : "config: set \(dot)")
        Task {
            _ = await model.patchPath(field.path, value: value, replacePaths: replacePaths, note: line)
        }
    }

    private func groupRow(_ field: OpenClawConfigField, open: Bool) -> some View {
        Button {
            let flip = {
                if flippedGroups.contains(field.id) { flippedGroups.remove(field.id) } else { flippedGroups.insert(field.id) }
            }
            if HQMotion.reduced { flip() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { flip() } }
        } label: {
            HStack(alignment: .center, spacing: dp(12)) {
                OpenClawConfigRowNames(title: field.title, help: field.help, strong: true)
                Image(systemName: "chevron.right")
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .openClawConfigRow(depth: field.depth)
            .contentShape(Rectangle())
        }
        .ocPress()
        .accessibilityValue(open ? "Open" : "Closed")
    }

    private func toggleRow(_ field: OpenClawConfigField, current: JSONValue?) -> some View {
        Toggle(isOn: Binding(
            get: { current?.bool ?? false },
            set: { next in save(field, .bool(next)) }
        )) {
            OpenClawConfigRowNames(title: field.title, help: field.help)
        }
        .ocSwitch()
        .disabled(!canWrite)
        .openClawConfigRow(depth: field.depth)
        .contextMenu { resetMenu(field, current: current) }
    }

    private func choiceRow(_ field: OpenClawConfigField, current: JSONValue?) -> some View {
        let picked = current?.string
        return HStack(alignment: .center, spacing: dp(12)) {
            OpenClawConfigRowNames(title: field.title, help: field.help)
            Menu {
                Button {
                    save(field, .null)
                } label: {
                    if picked == nil { Label("Default (unset)", systemImage: "checkmark") } else { Text("Default (unset)") }
                }
                ForEach(field.enumOptions, id: \.self) { option in
                    Button {
                        save(field, .string(option))
                    } label: {
                        if picked == option { Label(option, systemImage: "checkmark") } else { Text(option) }
                    }
                }
            } label: {
                OCMenuLabel(text: picked ?? "Default")
            }
            .disabled(!canWrite)
            .accessibilityLabel(field.title)
            .accessibilityValue(picked ?? "Default")
        }
        .openClawConfigRow(depth: field.depth)
    }

    private static func numberText(_ value: JSONValue?) -> String {
        guard let value, !value.isNull else { return "" }
        if case .number(let n) = value {
            return n.rounded() == n && abs(n) < 1e15 ? String(Int(n)) : String(n)
        }
        return value.string ?? ""
    }

    private func step(_ field: OpenClawConfigField, current: JSONValue?, by delta: Double) {
        let now: Double? = { if case .number(let n)? = current { return n } else { return nil } }()
        var next = (now ?? field.schema["default"]?.double ?? 0) + delta
        if let low = field.schema["minimum"]?.double { next = max(next, low) }
        if let high = field.schema["maximum"]?.double { next = min(next, high) }
        guard next != now else { return }
        save(field, .number(next))
    }

    private func numberRow(_ field: OpenClawConfigField, current: JSONValue?) -> some View {
        HStack(alignment: .center, spacing: dp(12)) {
            OpenClawConfigRowNames(title: field.title, help: field.help)
                .contentShape(Rectangle())
                .contextMenu { resetMenu(field, current: current) }
            HStack(spacing: dp(6)) {
                Button {
                    step(field, current: current, by: -1)
                } label: {
                    Image(systemName: "minus")
                }
                .ocButton(.secondary, iconOnly: true)
                .accessibilityLabel("Less")
                OpenClawConfigTextCell(
                    value: Self.numberText(current),
                    placeholder: "Default",
                    secure: false,
                    keyboard: field.integer ? .numberPad : .decimalPad,
                    centered: true,
                    disabled: !canWrite
                ) { text in
                    commit(field, current: current, text: text)
                }
                .frame(width: dp(84))
                .accessibilityLabel(field.title)
                Button {
                    step(field, current: current, by: 1)
                } label: {
                    Image(systemName: "plus")
                }
                .ocButton(.secondary, iconOnly: true)
                .accessibilityLabel("More")
            }
            .disabled(!canWrite)
        }
        .openClawConfigRow(depth: field.depth)
    }

    private func textRow(_ field: OpenClawConfigField, current: JSONValue?) -> some View {
        let redacted = current?.string == OpenClawConfigSchemaSupport.redactedSentinel
        let shown: String = {
            if redacted { return "" }
            if let text = current?.string { return text }
            return Self.numberText(current)
        }()
        let cell = OpenClawConfigTextCell(
            value: shown,
            placeholder: redacted ? "Blank keeps the stored secret" : (field.placeholder ?? "Default"),
            secure: field.sensitive || redacted,
            keyboard: .default,
            centered: false,
            disabled: !canWrite
        ) { text in
            commit(field, current: current, text: text)
        }
        .accessibilityLabel(field.title)
        let names = OpenClawConfigRowNames(title: field.title, help: field.help)
            .contentShape(Rectangle())
            .contextMenu { resetMenu(field, current: current) }
        return Group {
            if wide {
                HStack(alignment: .center, spacing: dp(12)) {
                    names
                    cell.frame(width: dp(260))
                }
            } else {
                VStack(alignment: .leading, spacing: dp(8)) {
                    names
                    cell
                }
            }
        }
        .openClawConfigRow(depth: field.depth)
    }

    /// A typed value: blank resets to the default (or keeps a stored secret), a number must read as one.
    private func commit(_ field: OpenClawConfigField, current: JSONValue?, text: String) {
        let redacted = current?.string == OpenClawConfigSchemaSupport.redactedSentinel
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if redacted { return }
            guard let current, !current.isNull else { return }
            save(field, .null)
            return
        }
        if field.kind == .number {
            if field.integer {
                guard let whole = Int(trimmed) else {
                    model.errorMessage = "\(field.title) needs a whole number."
                    return
                }
                save(field, .number(Double(whole)))
            } else {
                guard let number = Double(trimmed.replacingOccurrences(of: ",", with: ".")) else {
                    model.errorMessage = "\(field.title) needs a number."
                    return
                }
                save(field, .number(number))
            }
            return
        }
        save(field, .string(field.sensitive || redacted ? text : trimmed))
    }

    private func listRow(_ field: OpenClawConfigField, current: JSONValue?) -> some View {
        let items = (current?.array ?? []).compactMap(\.string)
        return OpenClawConfigListCell(title: field.title, help: field.help, items: items, disabled: !canWrite) { next in
            let replace = OpenClawConfigSchemaSupport.needsReplacePath(original: current, updatedArrayCount: next.count)
            save(field, .array(next.map(JSONValue.string)), replacePaths: replace ? [field.id] : [], note: "config: update \(field.id)")
        }
        .openClawConfigRow(depth: field.depth)
    }

    private func opaqueRow(_ field: OpenClawConfigField, current: JSONValue?) -> some View {
        let summary: String = {
            guard let current, !current.isNull else { return "Default" }
            if let object = current.object { return object.count == 1 ? "1 setting" : "\(object.count) settings" }
            if let list = current.array { return list.count == 1 ? "1 item" : "\(list.count) items" }
            return "Set"
        }()
        return HStack(alignment: .center, spacing: dp(12)) {
            OpenClawConfigRowNames(title: field.title, help: field.help)
            OCHint(summary)
            Button("Raw") {
                model.mode = .raw
                model.activeSectionKey = nil
            }
            .ocButton()
            .accessibilityLabel("Edit \(field.title) in Raw")
        }
        .openClawConfigRow(depth: field.depth)
    }

    // MARK: Schema reading

    private static func primaryType(of schema: JSONValue) -> String {
        if let t = schema["type"]?.string { return t }
        if let arr = schema["type"]?.array?.compactMap(\.string) {
            return arr.first(where: { $0 != "null" }) ?? "string"
        }
        if let variants = schema["anyOf"]?.array ?? schema["oneOf"]?.array {
            for v in variants {
                let t = primaryType(of: v)
                if t != "null" { return t }
            }
        }
        if schema["properties"]?.object != nil { return "object" }
        return "string"
    }

    private static func enumValues(of schema: JSONValue) -> [String] {
        if let arr = schema["enum"]?.array {
            return arr.compactMap(\.string)
        }
        if let variants = schema["anyOf"]?.array ?? schema["oneOf"]?.array {
            let lits = variants.compactMap { $0["const"]?.string ?? $0["enum"]?.array?.first?.string }
            if !lits.isEmpty { return lits }
        }
        return []
    }
}

// MARK: - Row pieces

/// A setting's name with its help under it.
private struct OpenClawConfigRowNames: View {
    var title: String
    var help: String
    var strong = false

    var body: some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(title)
                .font(strong ? OCLook.rowTitle.weight(.semibold) : OCLook.rowTitle)
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
            if !help.isEmpty {
                Text(help)
                    .font(OCLook.rowNote)
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }
}

private extension View {
    /// A row's room in the card; a group's settings sit 14 pt further in per level.
    func openClawConfigRow(depth: Int) -> some View {
        self
            .padding(.leading, dp(16) + dp(14) * CGFloat(depth))
            .padding(.trailing, dp(16))
            .padding(.vertical, dp(10))
            .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 36 : 44), alignment: .leading)
    }
}

/// A text, secret or number field that saves when the person is done with it (Return, or leaving the field).
private struct OpenClawConfigTextCell: View {
    var value: String
    var placeholder: String
    var secure: Bool
    var keyboard: UIKeyboardType
    var centered: Bool
    var disabled: Bool
    var commit: (String) -> Void

    @State private var text = ""
    @State private var revealed = false
    @State private var swapping = false
    @State private var lastCommitted: String?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: dp(6)) {
            Group {
                if secure && !revealed {
                    SecureField(placeholder, text: $text)
                } else {
                    TextField(placeholder, text: $text)
                }
            }
            .focused($focused)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .multilineTextAlignment(centered ? .center : .leading)
            .onSubmit { commitIfChanged() }
            if secure {
                Button {
                    swapping = focused
                    revealed.toggle()
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye").foregroundStyle(Color.hqLabel2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(revealed ? "Hide value" : "Show value")
            }
        }
        .ocField(mono: true)
        .disabled(disabled)
        .onAppear { text = value }
        .onChange(of: value) { _, now in
            lastCommitted = nil
            if !focused { text = now }
        }
        .onChange(of: focused) { _, now in
            if now {
                swapping = false
            } else if swapping {
                // The eye swapped the field for its other kind, which drops the focus: not a finished edit.
                swapping = false
            } else {
                commitIfChanged()
            }
        }
    }

    private func commitIfChanged() {
        guard !disabled, text != value, text != lastCommitted else { return }
        lastCommitted = text
        commit(text)
    }
}

/// A list of text: the count and Add beside the name, then one removable line per item.
private struct OpenClawConfigListCell: View {
    var title: String
    var help: String
    var items: [String]
    var disabled: Bool
    var onChange: ([String]) -> Void

    @State private var adding = false
    @State private var newText = ""
    @FocusState private var newFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .center, spacing: dp(10)) {
                OpenClawConfigRowNames(title: title, help: help)
                OCHint(items.count == 1 ? "1 item" : "\(items.count) items")
                Button("Add") {
                    adding = true
                    newFocused = true
                }
                .ocButton()
                .disabled(disabled)
                .accessibilityLabel("Add to \(title)")
            }
            if items.isEmpty && !adding {
                OCHint("No items yet. Tap Add to create one.")
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(spacing: dp(8)) {
                    Text(item)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        var next = items
                        guard next.indices.contains(index) else { return }
                        next.remove(at: index)
                        onChange(next)
                    } label: {
                        Image(systemName: "xmark").foregroundStyle(Color.hqRed)
                    }
                    .buttonStyle(.plain)
                    .disabled(disabled)
                    .accessibilityLabel("Remove \(item)")
                }
                .ocField(mono: true)
            }
            if adding {
                HStack(spacing: dp(8)) {
                    TextField("New item", text: $newText)
                        .focused($newFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { addItem() }
                    Button("Save") { addItem() }
                        .buttonStyle(.plain)
                        .foregroundStyle(OCColor.accentText)
                        .disabled(newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button {
                        adding = false
                        newText = ""
                    } label: {
                        Image(systemName: "xmark").foregroundStyle(Color.hqLabel2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel")
                }
                .ocField(mono: true)
                .disabled(disabled)
            }
        }
    }

    private func addItem() {
        let value = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        adding = false
        newText = ""
        onChange(items + [value])
    }
}
