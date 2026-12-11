// Pieces every gateway Settings page shares: the hosting controller, the failed-save banner (`SettingsSaveFailure`:
// the reason, Details, Copy, Try Again), the load states (`SettingsLoadError`, `GatewayWaiting`), and the value row.

import SwiftUI
import UIKit

/// A SwiftUI page on the Settings navigation stack.
final class SettingsPageController<Content: View>: UIHostingController<HQScaledRoot<Content>> {
    var onDisappear: (() -> Void)?

    init(title: String, _ content: Content) {
        super.init(rootView: HQScaledRoot(content, softEdgeOnlyScrolled: DeviceWord.isMac))
        self.title = title
        navigationItem.largeTitleDisplayMode = .never
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.paneGroupedPage
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || navigationController == nil { onDisappear?() }
    }
}

extension SettingsRouter {
    func push<V: View>(_ title: String, _ view: V, onDisappear: (() -> Void)? = nil) {
        let page = SettingsPageController(title: title, view)
        page.onDisappear = onDisappear
        push(page)
    }

    /// [mac] Stress test 2026-10-28 #51 (review): a chooser with many choices (a model) opened from a pop-up button. On
    /// the Mac it is a sheet over the page, with Cancel, so picking a value doesn't push a page; elsewhere a pushed page,
    /// as before. A pick closes it with `closeChooser()`.
    func openChooser<V: View>(_ title: String, _ view: V) {
        guard DeviceWord.isMac, let presenter else { push(title, view); return }
        // [macpass-settings2] A sheet: its cards sit the sheet's own inset in, as Bot Info's do (they were 15 pt in).
        let page = SettingsPageController(title: title, view.environment(\.macFormLeastSide, MacForm.sheetSide))
        let sheet = UINavigationController(rootViewController: page)
        page.navigationItem.leftBarButtonItem = .hqClose(.cancel, action: UIAction { [weak sheet] _ in
            sheet?.dismiss(animated: true)
        })
        // [macpass-settings2] The window's tall size from the start: it followed its page, so it opened short on
        // "Loading…", grew when the models came, and shrank again as Search Models narrowed the list.
        SheetStyle.apply(sheet, from: presenter, fixed: .greatestFiniteMagnitude)
        presenter.present(sheet, animated: true)
        chooserSheet = sheet
    }

    /// Closes what `openChooser` opened: the sheet on the Mac, the pushed page elsewhere.
    func closeChooser() {
        if let sheet = chooserSheet, sheet.presentingViewController != nil {
            sheet.dismiss(animated: true)
            chooserSheet = nil
        } else {
            navigation?.popViewController(animated: true)
        }
    }

    var gatewaySettings: (any GatewaySettingsServices)? { botSettingsOverride ?? (services as? GatewaySettingsServices) }

    /// Several pages at once (a search result: its page, then the field's editor on top).
    func push(_ controllers: [UIViewController]) {
        guard let navigation else { return }
        for controller in controllers { controller.navigationItem.largeTitleDisplayMode = .never }
        navigation.setViewControllers(navigation.viewControllers + controllers, animated: true)
    }
}

/// "Couldn’t save your change": shown on the page of the edit, with Details, Copy and Try Again (only when the page can
/// send the change again: a Try Again that only hid the card read as a retry that never happened, UX #201).
struct SaveFailureSection: View {
    let text: String
    let detail: String?
    let retry: (() -> Void)?
    let dismiss: () -> Void
    /// The card's scroll id and accessibility identifier: a page showing two cards gives the second its own.
    var anchor = SaveFailureSection.anchor
    @State private var showDetail = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: dp(6)) {
                Label("Couldn’t Save Your Change", systemImage: "exclamationmark.triangle.fill")
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqRed)
                Text(text)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail, let code = HQErrorReference.code(for: detail) {
                    HQBadge(text: code, tone: .danger, style: .soft)
                }
                if showDetail, let detail {
                    Text(detail)
                        .font(Font.hqMono(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .textSelection(.enabled)
                }
                HStack(spacing: dp(20)) {
                    if detail != nil, !showDetail {
                        Button("Details") { showDetail = true }
                    }
                    Button("Copy") {
                        UIPasteboard.general.string = ["Couldn’t save your change", text, detail ?? ""].filter { !$0.isEmpty }
                            .joined(separator: "\n")
                        Haptics.play(.success)
                        HQToast.copied()   // [toast] the one "Copied"
                    }
                    Spacer()
                    Button("Dismiss", action: dismiss).foregroundStyle(Color.hqLabel2)
                    if let retry {
                        Button("Try Again", action: retry)
                            .hqWeight(.semibold)
                            .accessibilityIdentifier("\(anchor).retry")
                    }
                }
                .buttonStyle(.borderless)
                .padding(.top, dp(4))
            }
            .padding(.vertical, dp(6))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(anchor)
            .id(anchor)
        }
    }
}

extension SaveFailureSection {
    /// The card's default scroll id (`saveFailureFeedback` scrolls up to it).
    static let anchor = "settings.save-failure"
}

extension View {
    /// UX #202: the failure card is the page's first section, often above the screen on a long page by the time a save
    /// fails, so a new failure is also felt (error haptic), heard (VoiceOver) and scrolled to. On the page's List;
    /// `anchor` is the card's (see `SaveFailureSection.anchor`).
    func saveFailureFeedback(_ failure: String?, anchor: String = SaveFailureSection.anchor) -> some View {
        modifier(SaveFailureFeedback(failure: failure, anchor: anchor))
    }
}

/// Only the page on screen reacts: the failure sources are shared (a store, the keys model), and Settings stacks
/// several pages that watch the same one, so covered pages stay quiet (one haptic, one announcement, no hidden scroll).
private struct SaveFailureFeedback: ViewModifier {
    let failure: String?
    let anchor: String
    @State private var onScreen = false

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onAppear { onScreen = true }
                .onDisappear { onScreen = false }
                .onChange(of: failure) { _, now in
                    guard let now, onScreen else { return }
                    Haptics.play(.error)
                    HQAnnounce.say("Couldn’t save your change. \(now)", priority: .high)
                    // Next turn: the card's row is in the list by then.
                    Task { @MainActor in HQMotion.withAnimation { proxy.scrollTo(anchor, anchor: .top) } }
                }
        }
    }
}

/// The store's failure as a section (nothing when there is none).
struct ConfigFailureSection: View {
    let store: GatewayConfigStore

    var body: some View {
        if let failure = store.failure {
            SaveFailureSection(text: failure.text, detail: failure.detail, retry: { store.retry() }, dismiss: { store.dismissFailure() })
        }
    }
}

/// A list that couldn't load: the reason and Try Again, in place of the rows (never a false empty state).
struct LoadFailureSection: View {
    let title: String
    let text: String
    let retry: () -> Void

    var body: some View {
        Section {
            HQBanner(
                tone: .warning,
                title: title,
                message: text,
                detail: text,
                route: "settings",
                actionTitle: "Try Again",
                actionIdentifier: "settings.load-retry",
                onAction: retry
            )
            .listRowInsets(EdgeInsets(top: dp(HQSpace.s4), leading: dp(HQSpace.s4), bottom: dp(HQSpace.s4), trailing: dp(HQSpace.s4)))
            .listRowBackground(Color.clear)
            .hqDesktopBareRow()
            .accessibilityIdentifier("settings.load-failure")
        }
    }
}

/// Rows on their way.
struct LoadingSection: View {
    var text = "Loading…"

    var body: some View {
        Section {
            HQDelayedProgressView(label: text, labelFont: Font.hq(.body))
                .padding(.vertical, dp(HQSpace.s6))
                .accessibilityIdentifier("settings.loading")
        }
    }
}

/// A title and a value to read, the value in the grey every page's values use. [mac] Stress test 2026-10-31 (#85 on
/// the rest): `LabeledContent(_, value:)` drew Billing's and About's values in the system's own grey, a shade off the
/// Gateway page's beside them.
struct InfoRow: View {
    var title: String
    var value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        LabeledContent {
            Text(value).foregroundStyle(Color.hqLabel2)
        } label: {
            Text(title).foregroundStyle(Color.hqLabel)
        }
    }
}

/// A row with a title, a value and a chevron that opens its editor. Uniform 1-line at standard text sizes (title wins
/// over value, matching `NavRow`); stacks cleanly at accessibility text sizes.
struct ValueRow: View {
    var title: String
    var value: String?
    var systemImage: String? = nil
    /// [mac] The row asks in a prompt (Rename) rather than opening a page: no › on the Mac, where › means a page, as the
    /// Gateway page's Name row has none (Mac polish #96).
    var opensPrompt = false
    var action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            let hasValue = value.map { !$0.isEmpty } ?? false
            let stacked = typeSize.isAccessibilitySize && hasValue
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(4))) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                Group {
                    if let systemImage {
                        // [mac] Stress test 2026-10-28 #58: the icon column every Settings row uses (Mixture of Agents'
                        // wide glyph sat off it). Owner 2026-11-01: on the iPhone too, the root's tiles, not blue glyphs.
                        SettingsRowLabel(title: title, systemImage: systemImage)
                    } else {
                        Text(title).foregroundStyle(Color.hqLabel)
                    }
                }
                .lineLimit(stacked ? nil : 1)
                .layoutPriority(1)
                if !stacked { Spacer(minLength: 12) }
                HStack(spacing: dp(4)) {
                    if let value, !value.isEmpty {
                        Text(value)
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(stacked ? nil : 1)
                            .truncationMode(.tail)
                            .multilineTextAlignment(stacked ? .leading : .trailing)
                    }
                    if !(opensPrompt && DeviceWord.isMac) { SettingsChevron() }  // [mac] Stress test 2026-10-28 #51: no › on the Mac
                }
            }
            .contentShape(Rectangle())
        }
        .hqMacFormRowHeight()   // [mac] Stress test 2026-10-28 round 8: the form's one row height (a row with a symbol was taller)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// [mac] Stress test 2026-10-28 #51 (review): a value picked from a long chooser (a model). On the Mac a form row whose
/// pop-up button opens the chooser (`SettingsRouter.openChooser`, a sheet); elsewhere the value row that pushes it.
struct ChooserRow: View {
    var title: String
    var value: String?
    /// [mac] The card's only control: its pop-up at the row's end, as Name's value and Bot Info's pop-ups are, not alone
    /// in the form's control column mid-row (Mac polish #92). A card of several keeps the column.
    var alone = false
    var action: () -> Void

    var body: some View {
        if DeviceWord.isMac {
            MacFormRow(label: title, trailing: alone) {
                MacChooserButton(label: title, value: value.flatMap { $0.isEmpty ? nil : $0 } ?? ConfigUnits.none, action: action)
            }
        } else {
            ValueRow(title: title, value: value, action: action)
        }
    }
}

/// A switch with its title (and a second line when there is one).
struct SwitchRow: View {
    var title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(title).foregroundStyle(Color.hqLabel).fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle).font(Font.hqDetail).foregroundStyle(Color.hqDetail).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(disabled)
        .hqMacFormRowHeight(multiline: subtitle != nil)   // [mac] Stress test 2026-10-28 round 8: the form's one row height
    }
}

extension View {
    /// The page sheet's look: inset grouped, plain language rows.
    /// [mac] Stress test 2026-10-28 #8, #51: a Mac form on the Mac (`hqMacForm`, inside the grouped page so its gap wins).
    func settingsList() -> some View { listStyle(.insetGrouped).hqMacForm().hqGroupedPage() }   // [desktoplook] the page follows the skin
}

/// [Mac AAA 2026-11-16] A row divider on whole screen pixels (`HQShape.hairline`) in the separator colour: SwiftUI's
/// `Divider()` lands between pixels at the Mac's 77 % and draws blurred.
struct SettingsHairline: View {
    /// [Mac AAA rest 2026-11-17] Also a vertical line (a pair's divider): the Mac's whole-pixel `HQHairline`, the
    /// system's one-pixel `Divider` on the iPhone and iPad, where the polish's 1 pt lines drew three times as thick.
    var axis: Axis = .horizontal

    var body: some View {
        #if targetEnvironment(macCatalyst)
        HQHairline(axis: axis)
        #else
        Divider()   // the iPhone and iPad keep theirs (a Divider takes the axis its stack gives it)
        #endif
    }
}

/// Intercept Escape before the native editor resigns and a pending preference can be saved.
extension View {
    func preferenceDraftEscape(while focused: Bool, _ discard: @escaping () -> Void) -> some View {
        modifier(PreferenceDraftEscape(focused: focused, discard: discard))
    }
}

private struct PreferenceDraftEscape: ViewModifier {
    let focused: Bool
    let discard: () -> Void
    @State private var binding = PreferenceDraftEscapeBinding()

    func body(content: Content) -> some View {
        content.onChange(of: focused) { _, active in
            if active {
                binding.discard = discard
                UIApplication.shared.sendAction(#selector(UIView.hqBindDraftEscape(_:)), to: nil, from: binding, for: nil)
            } else {
                binding.detach()
            }
        }.onDisappear { binding.detach() }
    }
}

@MainActor private final class PreferenceDraftEscapeBinding: NSObject {
    static var association: UInt8 = 0
    private weak var field: (UIView & UITextInput)?
    private weak var host: UIViewController?
    var discard: (() -> Void)?
    private let command = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(UIView.hqDiscardDraft(_:)))
    private var installed = false

    func attach(to field: UIView & UITextInput) {
        self.field = field
        var ancestor: UIResponder? = field
        while let next = ancestor, !(next is UIViewController) { ancestor = next.next }
        host = ancestor as? UIViewController
        objc_setAssociatedObject(field, &Self.association, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        command.wantsPriorityOverSystemBehavior = true
        if let textField = field as? UITextField {
            textField.addTarget(self, action: #selector(syncCommand), for: .editingChanged)
        } else {
            NotificationCenter.default.addObserver(self, selector: #selector(syncCommand), name: UITextView.textDidChangeNotification, object: field)
        }
        syncCommand()
    }

    @objc private func syncCommand() {
        guard let field else { return }
        // During composition the input method owns Escape.
        let enable = field.markedTextRange == nil
        guard enable != installed else { return }
        if enable { host?.addKeyCommand(command) } else { host?.removeKeyCommand(command) }
        installed = enable
    }

    func detach() {
        if let field {
            (field as? UITextField)?.removeTarget(self, action: #selector(syncCommand), for: .editingChanged)
            NotificationCenter.default.removeObserver(self, name: UITextView.textDidChangeNotification, object: field)
            if installed { host?.removeKeyCommand(command) }
            if objc_getAssociatedObject(field, &Self.association) as? PreferenceDraftEscapeBinding === self {
                objc_setAssociatedObject(field, &Self.association, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
        }
        field = nil
        host = nil
        installed = false
        discard = nil
    }
}

private extension UIView {
    @objc func hqBindDraftEscape(_ sender: Any?) {
        guard let editor = self as? (UIView & UITextInput) else { return }
        (sender as? PreferenceDraftEscapeBinding)?.attach(to: editor)
    }

    @objc func hqDiscardDraft(_ sender: UIKeyCommand) {
        guard let editor = self as? UITextInput, editor.markedTextRange == nil else { return }
        (objc_getAssociatedObject(self, &PreferenceDraftEscapeBinding.association) as? PreferenceDraftEscapeBinding)?.discard?()
    }
}
