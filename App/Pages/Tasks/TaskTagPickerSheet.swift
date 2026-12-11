// Compact tappable Tag Picker sheet for Tasks: tap existing tags to toggle them without typos,
// or type a new tag (comma-separated entries supported too).

import SwiftUI
import UIKit

enum TaskTagPickerSheet {
    static func make(selected: [String], existing: [String], onSave: @escaping ([String]) -> Void) -> UIViewController {
        let model = TaskTagPickerModel(selected: selected, existing: existing, onSave: onSave)
        let host = TaskTagPickerHost(model: model)
        let nav = ChatSheet.wrap(host, title: "Tags", detents: [.medium(), .large()])
        nav.preferredContentSize = CGSize(width: dp(440), height: dp(420))
        return nav
    }
}

@MainActor @Observable
final class TaskTagPickerModel {
    var selected: [String]
    private(set) var allKnown: [String]
    var input = ""
    @ObservationIgnored var onSave: ([String]) -> Void
    @ObservationIgnored weak var controller: UIViewController?

    init(selected: [String], existing: [String], onSave: @escaping ([String]) -> Void) {
        self.selected = selected
        self.allKnown = Self.unique(selected + existing)
        self.onSave = onSave
    }

    private static func unique(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for tag in tags {
            if seen.insert(tag.lowercased()).inserted { out.append(tag) }
        }
        return out
    }

    var query: String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasPrefix("#") { text.removeFirst() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var filteredKnown: [String] {
        let q = query.lowercased()
        guard !q.isEmpty, slots > 0, !input.contains(where: { $0 == "," || $0.isNewline }) else { return allKnown }
        return allKnown.filter { $0.lowercased().contains(q) }
    }

    private var typedTags: [String] {
        TodoViews.tagCandidates(from: input)
    }

    var slots: Int { max(0, 10 - selected.count) }

    var canAddTyped: Bool {
        let parsed = typedTags
        guard !parsed.isEmpty else { return false }
        return parsed.contains { candidate in !isSelected(candidate) }
    }

    func isSelected(_ tag: String) -> Bool {
        selected.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }

    func toggle(_ tag: String) {
        PagesHaptics.selection()
        if let idx = selected.firstIndex(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            selected.remove(at: idx)
        } else if selected.count < 10 {
            selected.append(tag)
        }
    }

    func addFromInput() {
        let parsed = typedTags
        guard !parsed.isEmpty else { return }
        PagesHaptics.selection()
        for tag in parsed where !isSelected(tag) && selected.count < 10 {
            selected.append(tag)
        }
        allKnown = Self.unique(allKnown + selected)
        input = parsed.filter { !isSelected($0) }.joined(separator: ", ")
    }

    /// Commits any typed tags in the field along with the tapped selection.
    @discardableResult func commit() -> Bool {
        if !typedTags.isEmpty { addFromInput() }
        guard !canAddTyped else { return false }
        onSave(selected)
        return true
    }
}

final class TaskTagPickerHost: UIHostingController<HQScaledRoot<TaskTagPickerView>> {
    let model: TaskTagPickerModel

    init(model: TaskTagPickerModel) {
        self.model = model
        super.init(rootView: HQScaledRoot(TaskTagPickerView(model: model)))
        model.controller = self
        title = "Tags"
        let save = UIBarButtonItem(title: "Save", primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            guard self.model.commit() else { return }
            self.dismiss(animated: true)
        })
        save.style = .prominent
        save.accessibilityIdentifier = "task.tags.save"
        navigationItem.rightBarButtonItem = save
        let cancel = UIBarButtonItem.hqClose(DeviceWord.isMac ? .cancel : .close, action: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        cancel.accessibilityIdentifier = "sheet.close"
        navigationItem.hqPlaceFormClose(cancel)
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

struct TaskTagPickerView: View {
    @Bindable var model: TaskTagPickerModel
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                HStack(spacing: dp(8)) {
                    Image(systemName: "tag").foregroundStyle(Color.hqLabel2).accessibilityHidden(true)
                    TextField("Filter or add tags (e.g. hiring, q4)", text: $model.input)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit {
                            if model.canAddTyped && model.slots > 0 { model.addFromInput() }
                        }
                        .accessibilityIdentifier("task.tags.field")
                    if model.canAddTyped {
                        Button("Add") { model.addFromInput() }
                            .font(Font.hq(.footnote, weight: .semibold))
                            .foregroundStyle(Color.hqTintText)
                            .buttonStyle(.plain)
                            .disabled(model.slots == 0)
                            .accessibilityIdentifier("task.tags.add-typed")
                    }
                }
            } footer: {
                HQSectionFooter {
                    Text(model.slots == 0 ? "No slots left. Remove a selected tag to add another, or clear the field to save." : "\(model.slots) of 10 slots left. Separate new tags with commas.")
                }
            }
            .hqSheetRows()

            if !model.filteredKnown.isEmpty {
                Section {
                    PagesFlowLayout(spacing: dp(8), lineSpacing: 8) {
                        ForEach(model.filteredKnown, id: \.self) { tag in
                            let on = model.isSelected(tag)
                            Button { model.toggle(tag) } label: {
                                HStack(spacing: dp(6)) {
                                    Image(systemName: "checkmark").font(Font.hq(.caption2, weight: .bold))
                                        .opacity(on ? 1 : 0).accessibilityHidden(true)
                                    Text(tag).lineLimit(1)
                                }
                                .font(Font.hq(.footnote, weight: .medium))
                                .foregroundStyle(on ? Color.hqTintText : Color.hqLabel)
                                .padding(.horizontal, dp(12)).padding(.vertical, dp(6))
                                .background(Capsule().fill(on ? Color.hqTint.opacity(0.18) : Color.hqFill3))
                                .overlay {
                                    if on { Capsule().strokeBorder(Color.hqTint.opacity(0.4), lineWidth: HQShape.hairline) }
                                }
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(!on && model.slots == 0)
                            .opacity(!on && model.slots == 0 ? 0.5 : 1)
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("task.tags.pick.\(tag)")
                        }
                    }
                    .padding(.vertical, dp(4))
                } header: {
                    HQSectionLabel { Text(model.selected.isEmpty ? "Existing Tags" : "Tags (\(model.selected.count)/10)") }
                }
                .hqSheetRows()
            }
        }
        .hqGroupedPage()
        .onAppear { focused = true }
    }
}
