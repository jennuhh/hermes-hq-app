// Recursive schema-driven OpenClaw Config Section Editor:
// edits booleans, enums, strings (sensitive/redacted-safe), numbers/integers, string arrays (auto `replacePaths` <= 256),
// nested objects (recursive NavigationLink), `null` reset-to-default, and displays `config.schema.lookup` reload impact.

import SwiftUI

struct OpenClawConfigSectionSheet: View {
    @Bindable var model: OpenClawConfigModel
    let path: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OpenClawConfigNodeEditor(model: model, path: path)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

struct OpenClawConfigNodeEditor: View {
    @Bindable var model: OpenClawConfigModel
    let path: [String]

    @State private var reloadKind: String?
    @State private var showAdvancedFields = false
    @State private var editingScalar: ScalarDraft?
    @State private var editingArray: ArrayDraft?

    struct ScalarDraft: Identifiable {
        var id: String { segments.joined(separator: ".") }
        var segments: [String]
        var title: String
        var help: String
        var kind: String // "string" | "number" | "integer" | "enum"
        var sensitive: Bool
        var enumOptions: [String]
        var text: String
        var wasRedacted: Bool
    }

    struct ArrayDraft: Identifiable {
        var id: String { segments.joined(separator: ".") }
        var segments: [String]
        var title: String
        var help: String
        var items: [String]
        var originalValue: JSONValue?
        var newItemText = ""
    }

    private var dotPath: String { path.joined(separator: ".") }

    private var sectionSchema: JSONValue {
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

    private var sectionTitle: String {
        let hint = OpenClawConfigSchemaSupport.hint(for: dotPath, in: model.uiHints)
        return hint.label ?? RosterText.trimmed(sectionSchema["title"]) ?? (path.last?.capitalized ?? "Settings")
    }

    private var childFields: [(key: String, schema: JSONValue, title: String, help: String, type: String, enumOpts: [String], advanced: Bool, sensitive: Bool, order: Int)] {
        let props = sectionSchema["properties"]?.object ?? [:]
        return props.keys.sorted().map { key in
            let sub = props[key] ?? .object([:])
            let subDot = (path + [key]).joined(separator: ".")
            let hint = OpenClawConfigSchemaSupport.hint(for: subDot, in: model.uiHints)
            let resolvedType = Self.primaryType(of: sub)
            let enumOpts = Self.enumValues(of: sub)
            return (
                key: key,
                schema: sub,
                title: hint.label ?? RosterText.trimmed(sub["title"]) ?? key,
                help: hint.help ?? RosterText.trimmed(sub["description"]) ?? "",
                type: resolvedType,
                enumOpts: enumOpts,
                advanced: hint.advanced,
                sensitive: hint.sensitive,
                order: hint.order ?? 999
            )
        }
        .filter { showAdvancedFields || !$0.advanced }
        .sorted { ($0.order, $0.title) < ($1.order, $1.title) }
    }

    var body: some View {
        List {
            if let reloadKind {
                Section {
                    LabeledContent("Reload Impact") {
                        Text(reloadKind == "restart" ? "Gateway Restart" : (reloadKind == "hot" ? "Hot Reload" : reloadKind.capitalized))
                            .font(Font.hq(.caption).weight(.semibold))
                            .foregroundStyle(reloadKind == "restart" ? Color.hqOrange : Color.hqGreen)
                    }
                }
            }

            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
            }

            if !childFields.isEmpty {
                Section {
                    Toggle("Show Advanced Fields", isOn: $showAdvancedFields)
                        .font(Font.hq(.subheadline))
                }

                Section {
                    ForEach(childFields, id: \.key) { field in
                        let subPath = path + [field.key]
                        let current = OpenClawConfigSchemaSupport.value(at: subPath, in: model.effectiveConfig)
                        fieldRow(field: field, subPath: subPath, current: current)
                    }
                } header: {
                    HQSectionLabel { Text(dotPath) }
                }
            } else {
                Section {
                    let current = OpenClawConfigSchemaSupport.value(at: path, in: model.effectiveConfig)
                    if let current, let data = try? current.encoded() {
                        Text(String(decoding: data, as: UTF8.self))
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                            .textSelection(.enabled)
                    } else {
                        Text("No structured properties declared here. Use the JSON5 tab to edit map keys directly.")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
            }

            if model.isAdmin && model.valid && OpenClawConfigSchemaSupport.value(at: path, in: model.effectiveConfig) != nil {
                Section {
                    Button("Reset \(sectionTitle) to Gateway Default", role: .destructive) {
                        Task {
                            _ = await model.patchPath(path, value: .null, note: "config: reset \(dotPath)")
                        }
                    }
                    .disabled(model.saving)
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .navigationTitle(sectionTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: dotPath) {
            if let res = try? await model.client.openClawNativeRequest(
                "config.schema.lookup",
                params: .object(["path": .string(dotPath)]),
                timeout: .seconds(10)
            ) {
                reloadKind = RosterText.trimmed(res["reloadKind"])
            }
        }
        .sheet(item: $editingScalar) { draft in
            scalarEditorSheet(draft)
        }
        .sheet(item: $editingArray) { draft in
            arrayEditorSheet(draft)
        }
    }

    @ViewBuilder
    private func fieldRow(
        field: (key: String, schema: JSONValue, title: String, help: String, type: String, enumOpts: [String], advanced: Bool, sensitive: Bool, order: Int),
        subPath: [String],
        current: JSONValue?
    ) -> some View {
        let canWrite = model.isAdmin && model.valid && !model.saving

        if field.type == "boolean" {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(field.title, isOn: Binding(
                    get: { current?.bool ?? false },
                    set: { next in
                        Task {
                            _ = await model.patchPath(subPath, value: .bool(next), note: "config: set \(subPath.joined(separator: "."))")
                        }
                    }
                ))
                .disabled(!canWrite)
                if !field.help.isEmpty {
                    Text(field.help).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                }
            }
        } else if field.type == "object", field.schema["properties"]?.object != nil {
            NavigationLink {
                OpenClawConfigNodeEditor(model: model, path: subPath)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(field.title).font(Font.hq(.body))
                    if !field.help.isEmpty {
                        Text(field.help).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                    }
                }
            }
        } else if field.type == "array" {
            let items = (current?.array ?? []).compactMap(\.string)
            Button {
                editingArray = ArrayDraft(
                    segments: subPath,
                    title: field.title,
                    help: field.help,
                    items: items,
                    originalValue: current
                )
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.title).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                        if !field.help.isEmpty {
                            Text(field.help).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                        }
                    }
                    Spacer()
                    Text("\(items.count) item(s)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                    Image(systemName: "chevron.right").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                }
            }
            .buttonStyle(.plain)
            .disabled(!canWrite)
        } else {
            let displayVal: String = {
                guard let current, !current.isNull else { return "Default" }
                if let s = current.string {
                    if s == OpenClawConfigSchemaSupport.redactedSentinel || field.sensitive { return "••••••••" }
                    return s
                }
                if let n = current.double {
                    return n.rounded() == n ? String(Int(n)) : String(n)
                }
                if let data = try? current.encoded() { return String(decoding: data, as: UTF8.self) }
                return "Set"
            }()
            Button {
                let rawStr: String = {
                    if let s = current?.string {
                        return s == OpenClawConfigSchemaSupport.redactedSentinel ? "" : s
                    }
                    if let n = current?.double {
                        return n.rounded() == n ? String(Int(n)) : String(n)
                    }
                    return ""
                }()
                editingScalar = ScalarDraft(
                    segments: subPath,
                    title: field.title,
                    help: field.help,
                    kind: !field.enumOpts.isEmpty ? "enum" : field.type,
                    sensitive: field.sensitive || current?.string == OpenClawConfigSchemaSupport.redactedSentinel,
                    enumOptions: field.enumOpts,
                    text: rawStr,
                    wasRedacted: current?.string == OpenClawConfigSchemaSupport.redactedSentinel
                )
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.title).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                        if !field.help.isEmpty {
                            Text(field.help).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                        }
                    }
                    Spacer()
                    Text(displayVal)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .disabled(!canWrite)
        }
    }

    private func scalarEditorSheet(_ draft: ScalarDraft) -> some View {
        NavigationStack {
            Form {
                Section {
                    if !draft.enumOptions.isEmpty {
                        Picker(draft.title, selection: Binding(
                            get: { editingScalar?.text ?? draft.text },
                            set: { editingScalar?.text = $0 }
                        )) {
                            Text("Default (Unset)").tag("")
                            ForEach(draft.enumOptions, id: \.self) { opt in
                                Text(opt).tag(opt)
                            }
                        }
                    } else if draft.sensitive {
                        SecureField(draft.wasRedacted ? "Enter new secret (blank keeps existing)" : "Enter secret value", text: Binding(
                            get: { editingScalar?.text ?? draft.text },
                            set: { editingScalar?.text = $0 }
                        ))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    } else {
                        TextField("Value (blank resets to default)", text: Binding(
                            get: { editingScalar?.text ?? draft.text },
                            set: { editingScalar?.text = $0 }
                        ))
                        .font(Font.hqSystem(.body, design: .monospaced))
                        .keyboardType(draft.kind == "integer" ? .numberPad : (draft.kind == "number" ? .decimalPad : .default))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    }
                } header: {
                    HQSectionLabel { Text(draft.segments.joined(separator: ".")) }
                } footer: {
                    if !draft.help.isEmpty {
                        HQSectionFooter { Text(draft.help) }
                    }
                }

                Section {
                    Button("Clear / Reset to Default", role: .destructive) {
                        let segs = draft.segments
                        Task {
                            if await model.patchPath(segs, value: .null, note: "config: reset \(segs.joined(separator: "."))") {
                                editingScalar = nil
                            }
                        }
                    }
                    .disabled(model.saving)
                }
            }
            .hqGroupedPage()
            .navigationTitle(draft.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editingScalar = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.saving ? "Saving…" : "Save") {
                        guard let current = editingScalar else { return }
                        let trimmed = current.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if current.wasRedacted && trimmed.isEmpty {
                            editingScalar = nil
                            return
                        }
                        let val: JSONValue
                        if trimmed.isEmpty {
                            val = .null
                        } else if current.kind == "integer", let i = Int(trimmed) {
                            val = .number(Double(i))
                        } else if current.kind == "number", let d = Double(trimmed) {
                            val = .number(d)
                        } else {
                            val = .string(current.sensitive ? current.text : trimmed)
                        }
                        Task {
                            if await model.patchPath(current.segments, value: val, note: "config: set \(current.segments.joined(separator: "."))") {
                                editingScalar = nil
                            }
                        }
                    }
                    .disabled(model.saving)
                }
            }
        }
    }

    private func arrayEditorSheet(_ draft: ArrayDraft) -> some View {
        NavigationStack {
            Form {
                Section {
                    let currentItems = editingArray?.items ?? draft.items
                    if currentItems.isEmpty {
                        Text("No entries.").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(Array(currentItems.enumerated()), id: \.offset) { idx, item in
                            HStack {
                                Text(item).font(Font.hqSystem(.footnote, design: .monospaced))
                                Spacer()
                                Button(role: .destructive) {
                                    editingArray?.items.remove(at: idx)
                                } label: {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(Color.hqRed)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    HStack {
                        TextField("Add item…", text: Binding(
                            get: { editingArray?.newItemText ?? "" },
                            set: { editingArray?.newItemText = $0 }
                        ))
                        .font(Font.hqSystem(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Button("Add") {
                            let val = (editingArray?.newItemText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !val.isEmpty else { return }
                            editingArray?.items.append(val)
                            editingArray?.newItemText = ""
                        }
                    }
                } header: {
                    HQSectionLabel { Text(draft.segments.joined(separator: ".")) }
                } footer: {
                    if !draft.help.isEmpty {
                        HQSectionFooter { Text(draft.help) }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(draft.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editingArray = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.saving ? "Saving…" : "Save") {
                        guard let current = editingArray else { return }
                        let dot = current.segments.joined(separator: ".")
                        let replace = OpenClawConfigSchemaSupport.needsReplacePath(original: current.originalValue, updatedArrayCount: current.items.count)
                            ? [dot] : []
                        Task {
                            if await model.patchPath(
                                current.segments,
                                value: .array(current.items.map(JSONValue.string)),
                                replacePaths: replace,
                                note: "config: update \(dot)"
                            ) {
                                editingArray = nil
                            }
                        }
                    }
                    .disabled(model.saving)
                }
            }
        }
    }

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
