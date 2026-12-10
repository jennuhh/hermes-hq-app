// [proactivity-settings] Focused native subpages and shared row helpers for Settings › Proactivity (Beta).
// Every subpage binds directly to `ProactivityBetaModel` so edits save live through the same serialized queue and
// reflect immediately on the main Proactivity screen when navigating back.
// [proactivity-080] The Midday and How It Speaks Up subpages are gone (midday is a switch and a time on the main
// page; Speak Up is a switch there); Advanced holds Put Overdue Items First and the plugin's finer settings.

import SwiftUI
import UIKit

// MARK: - Shared Row & Footer Helpers

/// Keeps a section's standing footer steady and shows any section-local notice or error right beneath it.
struct ProactivitySectionFooter<Standing: View>: View {
    @Bindable var model: ProactivityBetaModel
    var place: ProactivityBetaModel.Place
    @ViewBuilder var standing: () -> Standing

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            standing()
            if let feedback = model.feedback, feedback.place == place {
                HQSectionFooter {
                    Label {
                        Text(feedback.words)
                    } icon: {
                        Image(systemName: feedback.isError ? "exclamationmark.circle" : "checkmark.circle")
                    }
                    .foregroundStyle(feedback.isError ? Color.hqRed : Color.hqLabel2)
                    .accessibilityIdentifier(feedback.isError ? "proactivity.error" : "proactivity.notice")
                }
                .transition(.opacity)
                if let action = feedback.action {
                    ProactivityFooterButton(title: action.title, id: "proactivity.notice-action") {
                        model.perform(action)
                    }
                    .transition(.opacity)
                }
            }
        }
    }
}

/// [proactivity-080] A small tinted button under a footer line ("Open Chat", "Check In Now", "Try Again").
struct ProactivityFooterButton: View {
    var title: String
    var busy = false
    var id: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: dp(6)) {
                if busy { ProgressView().controlSize(.small) }
                Text(title).font(Font.hq(.footnote, weight: .semibold))
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.hqTintText)
        .disabled(busy)
        .accessibilityIdentifier(id)
    }
}

/// [proactivity-080] What it reads and where that goes, under every switch that turns it on.
struct ProactivityDisclosureFooter: View {
    var body: some View {
        HQSectionFooter {
            Label {
                Text(ProactivityBeta.disclosure)
            } icon: {
                Image(systemName: "checkmark.shield").foregroundStyle(Color.hqGreen)
            }
        }
        .accessibilityIdentifier("proactivity.disclosure")
    }
}

/// [proactivity-080] A switch and, while it is on, its time, on one uniform 1-line row (Midday Check-In, Night-Before Heads-Up).
struct ProactivitySwitchTimeRow: View {
    var title: String
    var symbol: String
    var hint: String? = nil
    var isOn: Bool
    var time: String
    var timeTint: Color? = nil
    var id: String
    var setOn: (Bool) -> Void
    var setTime: (String) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: dp(10)) {
            SettingsRowLabel(title: title, systemImage: symbol)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if isOn { timePicker }
            Toggle(title, isOn: Binding(get: { isOn }, set: { next in
                Haptics.play(.selection)
                setOn(next)
            }))
            .labelsHidden()
            .accessibilityHint(hint ?? "")
            .accessibilityIdentifier(id)
        }
        .help(hint ?? "")
        .hqMacFormRowHeight()
    }

    @ViewBuilder private var timePicker: some View {
        let binding = Binding(get: { time }, set: { (next: String) in
            guard next != time else { return }
            Haptics.play(.selection)
            setTime(next)
        })
        let options = ProactivityBeta.halfHours(including: time)
        if DeviceWord.isMac {
            MacPopUp(label: "\(title) Time", selection: binding, options: options) { ProactivityBeta.clockWords($0) }
                .accessibilityIdentifier("\(id)-time")
                .hqMacSettingsControl()
                .fixedSize()
        } else {
            Menu {
                Picker("\(title) Time", selection: binding) {
                    ForEach(options, id: \.self) { Text(ProactivityBeta.clockWords($0)).tag($0) }
                }
            } label: {
                Text(ProactivityBeta.clockWords(time))
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(timeTint ?? Color.hqTintText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minHeight: dp(44))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(title) Time")
            .accessibilityValue(ProactivityBeta.clockWords(time))
            .accessibilityIdentifier("\(id)-time")
        }
    }
}

/// A uniform 1-line Settings navigation row with an icon tile, title, live trailing summary value,
/// and disclosure chevron (hidden on Mac, matching `NavRow`). Context lives in accessibilityHint and Mac tooltip.
struct ProactivityNavRow: View {
    var title: String
    var systemImage: String? = nil
    var hint: String? = nil
    var value: String? = nil
    var valueTint: Color? = nil
    var action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            let stacked = typeSize >= .xxxLarge && value != nil
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(4))) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                SettingsRowLabel(title: title, systemImage: systemImage)
                    .lineLimit(stacked ? nil : 1)
                    .layoutPriority(1)
                if !stacked { Spacer(minLength: 12) }
                HStack(spacing: dp(4)) {
                    if let value {
                        Text(value)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(valueTint ?? Color.hqLabel2)
                            .multilineTextAlignment(stacked ? .leading : .trailing)
                            .lineLimit(stacked ? 2 : 1)
                            .truncationMode(.tail)
                    }
                    SettingsChevron()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hqMacFormRowHeight()
        .hqMacRowHover()
        .accessibilityElement(children: .combine)
        .accessibilityHint(hint ?? "")
        .help(hint ?? "")
        .accessibilityAddTraits(.isButton)
    }
}

/// A uniform 1-line row that picks one of `options`: a pop-up button on the Mac, a menu on iPhone and iPad.
struct ProactivityChoiceRow<Value: Hashable>: View {
    var label: String
    var symbol: String
    var hint: String? = nil
    var id: String
    var selection: Value
    var options: [Value]
    var title: (Value) -> String
    var set: (Value) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let binding = Binding(get: { selection }, set: { (next: Value) in
            guard next != selection else { return }
            Haptics.play(.selection)
            set(next)
        })
        if DeviceWord.isMac {
            HStack(spacing: dp(12)) {
                SettingsRowLabel(title: label, systemImage: symbol)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 12)
                MacPopUp(label: label, selection: binding, options: options, title: title)
                    .accessibilityIdentifier(id)
                    .hqMacSettingsControl()
            }
            .hqMacFormRowHeight()
            .accessibilityHint(hint ?? "")
            .help(hint ?? "")
        } else {
            SettingsMenuRowFace(
                label: SettingsRowLabel(title: label, systemImage: symbol)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .layoutPriority(1),
                value: title(selection)
            )
            .overlay {
                Menu {
                    Picker(label, selection: binding) {
                        ForEach(options, id: \.self) { Text(title($0)).tag($0) }
                    }
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .accessibilityLabel(label)
                .accessibilityValue(title(selection))
                .accessibilityHint(hint ?? "")
                .accessibilityIdentifier(id)
            }
        }
    }
}

/// Radio/checkmark choice row matching `VoiceSettingsPages` (leading radio on Mac, trailing checkmark on iOS).
struct ProactivityRadioRow: View {
    var title: String
    var detail: String
    var selected: Bool
    var id: String
    var action: () -> Void

    var body: some View {
        Button {
            guard !selected else { return }
            Haptics.play(.selection)
            action()
        } label: {
            HStack(alignment: DeviceWord.isMac ? .firstTextBaseline : .center,
                   spacing: DeviceWord.isMac ? MacForm.radioGap : dp(16)) {
                HQRadioMark(selected: selected)
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text(title).foregroundStyle(Color.hqLabel)
                    Text(detail)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HQCheckMark(selected: selected)
            }
            .hqRowPadding(4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(id)
        .hqRadioRow()
    }
}

/// Simple wrapping horizontal flow layout for plain-English starter chips.
struct ProactivityWrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
            totalWidth = max(totalWidth, min(x - spacing, maxWidth))
        }
        return CGSize(width: totalWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}

// MARK: - 1. Morning Check-In

struct ProactivityMorningPage: View {
    @Bindable var model: ProactivityBetaModel

    var body: some View {
        List { Group {
            if let status = model.status {
                Section {
                    let morningHelp = "One short summary in \(model.botName)’s chat each morning."
                    Toggle(isOn: Binding(
                        get: { status.morningCheckin },
                        set: { next in
                            Haptics.play(.selection)
                            model.set("morning_checkin", .bool(next), at: .schedule) { $0.morningCheckin = next }
                        }
                    )) {
                        SettingsRowLabel(
                            title: "Morning Check-In",
                            systemImage: ProactivityBeta.symbol
                        )
                    }
                    .accessibilityHint(morningHelp)
                    .help(morningHelp)
                    .accessibilityIdentifier("proactivity.morning-checkin")
                } footer: {
                    HQSectionFooter { Text("One short summary in \(model.botName)’s chat each morning.") }
                }

                if status.morningCheckin {
                    // [proactivity-080] Only while it posts (not with Speak Up off or only on the Proactivity page).
                    let clash = ProactivityBeta.quietClashes(status).morning
                    let quietMorningHelp = "Send a one-line all-clear when nothing needs you."
                    Section {
                        ProactivityChoiceRow(
                            label: "Time",
                            symbol: "clock",
                            id: "proactivity.checkin-time",
                            selection: status.checkinTime,
                            options: ProactivityBeta.halfHours(including: status.checkinTime),
                            title: { ProactivityBeta.clockWords($0) }
                        ) { next in
                            model.set("checkin_time", .string(next), at: .schedule) { $0.checkinTime = next }
                        }

                        Toggle(isOn: Binding(
                            get: { status.morningAllClear },
                            set: { next in
                                Haptics.play(.selection)
                                model.set("morning_all_clear", .bool(next), at: .schedule) { $0.morningAllClear = next }
                            }
                        )) {
                            SettingsRowLabel(
                                title: "Say So on a Quiet Morning",
                                systemImage: "checkmark.circle"
                            )
                        }
                        .accessibilityHint(quietMorningHelp)
                        .help(quietMorningHelp)
                        .accessibilityIdentifier("proactivity.morning-all-clear")
                    } header: {
                        HQSectionLabel { Text("Timing") }
                    } footer: {
                        ProactivitySectionFooter(model: model, place: .schedule) {
                            VStack(alignment: .leading, spacing: dp(6)) {
                                if clash {
                                    HQSectionFooter {
                                        Label {
                                            Text(ProactivityBeta.quietClashWords(status, slot: "morning"))
                                        } icon: {
                                            Image(systemName: "exclamationmark.triangle")
                                        }
                                        .foregroundStyle(Color.hqOrange)
                                    }
                                }
                                HQSectionFooter { Text("\(ProactivityBeta.clockZoneNote(status)) Its days are the main page’s Active Days. Say So on a Quiet Morning sends a one-line all-clear when nothing needs you.") }
                            }
                        }
                    }
                }
            }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)
        .hqGroupedPage()
        .listStyle(.insetGrouped)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.status?.morningCheckin)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.feedback)
        .accessibilityIdentifier("settings.proactivity-morning-page")
    }
}

// MARK: - 2. Quiet Hours

struct ProactivityQuietHoursPage: View {
    @Bindable var model: ProactivityBetaModel

    var body: some View {
        List { Group {
            if let status = model.status {
                Section {
                    ProactivityChoiceRow(
                        label: "Quiet From",
                        symbol: "moon",
                        id: "proactivity.quiet-start",
                        selection: status.quietStart,
                        options: ProactivityBeta.halfHours(including: status.quietStart),
                        title: { ProactivityBeta.clockWords($0) }
                    ) { next in
                        model.set("quiet_start", .string(next), at: .schedule) { $0.quietStart = next }
                    }

                    ProactivityChoiceRow(
                        label: "Quiet Until",
                        symbol: "sunrise",
                        id: "proactivity.quiet-end",
                        selection: status.quietEnd,
                        options: ProactivityBeta.halfHours(including: status.quietEnd),
                        title: { ProactivityBeta.clockWords($0) }
                    ) { next in
                        model.set("quiet_end", .string(next), at: .schedule) { $0.quietEnd = next }
                    }
                } header: {
                    HQSectionLabel { Text("Quiet Window") }
                } footer: {
                    ProactivitySectionFooter(model: model, place: .schedule) {
                        VStack(alignment: .leading, spacing: dp(6)) {
                            if status.quietHoursActive {
                                HQSectionFooter {
                                    Label {
                                        Text("Quiet hours are active right now until \(ProactivityBeta.clockWords(status.quietEnd)).")
                                    } icon: {
                                        Image(systemName: "moon.fill")
                                    }
                                    .foregroundStyle(Color.hqTint)
                                }
                            }
                            if let overlap = ProactivityBeta.quietOverlapNote(status) {
                                HQSectionFooter {
                                    Label {
                                        Text(overlap)
                                    } icon: {
                                        Image(systemName: "exclamationmark.triangle")
                                    }
                                    .foregroundStyle(Color.hqOrange)
                                }
                            }
                            HQSectionFooter {
                                Text("\(ProactivityBeta.quietHoursRuleWords) \(ProactivityBeta.clockZoneNote(status))")
                            }
                        }
                    }
                }
            }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)
        .hqGroupedPage()
        .listStyle(.insetGrouped)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.feedback)
        .accessibilityIdentifier("settings.proactivity-quiet-hours-page")
    }
}

// MARK: - 3. What It May Read (Sources)

struct ProactivitySourcesPage: View {
    @Bindable var model: ProactivityBetaModel

    var body: some View {
        List { Group {
            if let status = model.status {
                Section {
                    let chatsHelp = "Private chats with \(model.botName). Never group chats, scheduled jobs, or helper agents."
                    Toggle(isOn: Binding(
                        get: { status.scanRecentChats },
                        set: { next in
                            Haptics.play(.selection)
                            model.set("scan_recent_chats", .bool(next), at: .sources) { $0.scanRecentChats = next }
                        }
                    )) {
                        SettingsRowLabel(
                            title: "Your 1:1 Chats",
                            systemImage: "bubble.left.and.bubble.right"
                        )
                    }
                    .accessibilityHint(chatsHelp)
                    .help(chatsHelp)
                    .accessibilityIdentifier("proactivity.source-chats")

                    let appsHelp = "Calendar, email, docs, and chat apps connected to \(model.botName). Needed for Daytime Heads-Ups."
                    Toggle(isOn: Binding(
                        get: { status.scoutToolsEnabled },
                        set: { next in
                            Haptics.play(.selection)
                            model.set("scout_tools_enabled", .bool(next), at: .sources) { $0.scoutToolsEnabled = next }
                        }
                    )) {
                        SettingsRowLabel(
                            title: "Connected Apps",
                            systemImage: "square.grid.2x2"
                        )
                    }
                    .accessibilityHint(appsHelp)
                    .help(appsHelp)
                    .accessibilityIdentifier("proactivity.source-apps")

                    if model.isMainBot {
                        let botsHelp = "Summarizes unanswered updates from your other bots so you hear everything in one place."
                        Toggle(isOn: Binding(
                            get: { status.watchAllBots },
                            set: { next in
                                Haptics.play(.selection)
                                model.set("watch_all_bots", .bool(next), at: .sources) { $0.watchAllBots = next }
                            }
                        )) {
                            SettingsRowLabel(
                                title: "Your Other Bots",
                                systemImage: "person.crop.rectangle.stack"
                            )
                        }
                        .accessibilityHint(botsHelp)
                        .help(botsHelp)
                        .accessibilityIdentifier("proactivity.source-bots")
                    }

                    if ProactivityBeta.supports(status, since: ProactivityBeta.gbrainVersion) {
                        let gbrainHelp = ProactivityBeta.gbrainSourceSubtitle(available: status.gbrainAvailable)
                        Toggle(isOn: Binding(
                            get: { status.gbrainEnabled },
                            set: { next in
                                Haptics.play(.selection)
                                model.set("gbrain_enabled", .bool(next), at: .sources) { $0.gbrainEnabled = next }
                            }
                        )) {
                            SettingsRowLabel(
                                title: ProactivityBeta.gbrainSourceTitle,
                                systemImage: "brain"
                            )
                        }
                        .accessibilityHint(gbrainHelp)
                        .help(gbrainHelp)
                        .accessibilityIdentifier("proactivity.source-gbrain")
                    }
                } header: {
                    HQSectionLabel { Text("Sources") }
                } footer: {
                    ProactivitySectionFooter(model: model, place: .sources) {
                        VStack(alignment: .leading, spacing: dp(6)) {
                            if ProactivityBeta.supports(status, since: ProactivityBeta.gbrainVersion), !status.gbrainAvailable {
                                HQSectionFooter { Text(ProactivityBeta.gbrainSourceSubtitle(available: false)) }
                            }
                            HQSectionFooter {
                                Label {
                                    Text(ProactivityBeta.disclosure)
                                } icon: {
                                    Image(systemName: "checkmark.shield").foregroundStyle(Color.hqGreen)
                                }
                            }
                        }
                    }
                }
            }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)
        .hqGroupedPage()
        .listStyle(.insetGrouped)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.feedback)
        .accessibilityIdentifier("settings.proactivity-sources-page")
    }
}

// MARK: - 4. Where It Tells You (Delivery)

struct ProactivityDeliveryPage: View {
    @Bindable var model: ProactivityBetaModel

    var body: some View {
        List { Group {
            if let status = model.status {
                Section {
                    ForEach(ProactivityBeta.placeChoices(botName: model.botName), id: \.value) { choice in
                        ProactivityRadioRow(
                            title: choice.title,
                            detail: choice.detail,
                            selected: status.findsGoTo == choice.value,
                            id: "proactivity.place.\(choice.value)"
                        ) {
                            // [proactivity-080] Only the pick changes here; where finds really go (`inbox`) waits
                            // for the plugin's answer, which may fall back (no chat delivery, no Ideas).
                            model.set("finds_go_to", .string(choice.value), at: .delivery) {
                                $0.findsGoTo = choice.value
                            }
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Delivery") }
                } footer: {
                    let note = model.isPending("finds_go_to") ? nil : ProactivityBeta.deliveryNote(status)
                    if status.findsGoTo != "chat" || note != nil {
                        ProactivitySectionFooter(model: model, place: .delivery) {
                            if let note {
                                HQSectionFooter {
                                    Label {
                                        Text(note)
                                    } icon: {
                                        Image(systemName: "info.circle")
                                    }
                                }
                                .accessibilityIdentifier("proactivity.delivery-note")
                            }
                        }
                    }
                }

                if status.findsGoTo == "chat" {
                    let lookupHelp = "Before messaging about something urgent, does a quick read-only lookup first."
                    Section {
                        Toggle(isOn: Binding(
                            get: { status.chatLookup },
                            set: { next in
                                Haptics.play(.selection)
                                model.set("chat_lookup", .bool(next), at: .delivery) { $0.chatLookup = next }
                            }
                        )) {
                            SettingsRowLabel(
                                title: "Look Into It First",
                                systemImage: "doc.text.magnifyingglass"
                            )
                        }
                        .accessibilityHint(lookupHelp)
                        .help(lookupHelp)
                        .accessibilityIdentifier("proactivity.chat-lookup")
                    } header: {
                        HQSectionLabel { Text("Before Messaging") }
                    } footer: {
                        ProactivitySectionFooter(model: model, place: .delivery) {
                            HQSectionFooter { Text(lookupHelp) }
                        }
                    }
                }
            }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)
        .hqGroupedPage()
        .listStyle(.insetGrouped)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.status?.findsGoTo)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.feedback)
        .accessibilityIdentifier("settings.proactivity-delivery-page")
    }
}

// MARK: - 5. Watch For & Leave Alone (Guidance)

struct ProactivityGuidancePage: View {
    @Bindable var model: ProactivityBetaModel
    @State private var focusDraft = ""
    @State private var skipDraft = ""
    @State private var initialized = false

    var body: some View {
        List { Group {
            if model.status != nil {
                Section {
                    TextField(
                        "Replies I owe people, anything with a date this week.",
                        text: $focusDraft,
                        axis: .vertical
                    )
                    .lineLimit(3...6)
                    .font(Font.hq(.body))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityLabel("Watch for")
                    .accessibilityIdentifier("proactivity.focus-note")
                    .onChange(of: focusDraft) { _, next in
                        guard initialized else { return }
                        saveFocus(next, debounceMs: 800)
                    }

                    starterStrip(
                        starters: ProactivityBeta.watchForStarters,
                        current: focusDraft
                    ) { starter in
                        focusDraft = ProactivityBeta.appendStarter(starter, to: focusDraft)
                        saveFocus(focusDraft, debounceMs: 0)
                    }
                } header: {
                    HStack {
                        HQSectionLabel { Text("Watch For") }
                        Spacer()
                        if !focusDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("Clear") {
                                Haptics.play(.selection)
                                focusDraft = ""
                                saveFocus("", debounceMs: 0)
                            }
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqTintText)
                            .buttonStyle(.plain)
                        }
                    }
                } footer: {
                    HQSectionFooter { Text("In your own words, what \(model.botName) should look out for.") }
                }

                Section {
                    TextField(
                        "Family plans, passing ideas, routine updates.",
                        text: $skipDraft,
                        axis: .vertical
                    )
                    .lineLimit(3...6)
                    .font(Font.hq(.body))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityLabel("Leave alone")
                    .accessibilityIdentifier("proactivity.skip-note")
                    .onChange(of: skipDraft) { _, next in
                        guard initialized else { return }
                        saveSkip(next, debounceMs: 800)
                    }

                    starterStrip(
                        starters: ProactivityBeta.leaveAloneStarters,
                        current: skipDraft
                    ) { starter in
                        skipDraft = ProactivityBeta.appendStarter(starter, to: skipDraft)
                        saveSkip(skipDraft, debounceMs: 0)
                    }
                } header: {
                    HStack {
                        HQSectionLabel { Text("Leave Alone") }
                        Spacer()
                        if !skipDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("Clear") {
                                Haptics.play(.selection)
                                skipDraft = ""
                                saveSkip("", debounceMs: 0)
                            }
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqTintText)
                            .buttonStyle(.plain)
                        }
                    }
                } footer: {
                    ProactivitySectionFooter(model: model, place: .guidance) {
                        HQSectionFooter {
                            Text("What \(model.botName) should never bring up. Changes save automatically.")
                        }
                    }
                }
            }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)
        .hqGroupedPage()
        .listStyle(.insetGrouped)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.feedback)
        .accessibilityIdentifier("settings.proactivity-guidance-page")
        .onAppear {
            if let status = model.status, !initialized {
                focusDraft = status.focusNote
                skipDraft = status.skipNote
                initialized = true
            }
        }
        .onDisappear {
            model.flushPending("focus_note")
            model.flushPending("skip_note")
        }
    }

    private func saveFocus(_ text: String, debounceMs: UInt64) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (model.status?.focusNote ?? "") else { return }
        model.set("focus_note", .string(trimmed), at: .guidance, note: "Saved.", debounceMs: debounceMs) {
            $0.focusNote = trimmed
        }
    }

    private func saveSkip(_ text: String, debounceMs: UInt64) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (model.status?.skipNote ?? "") else { return }
        model.set("skip_note", .string(trimmed), at: .guidance, note: "Saved.", debounceMs: debounceMs) {
            $0.skipNote = trimmed
        }
    }

    private func starterStrip(starters: [String], current: String, onTap: @escaping (String) -> Void) -> some View {
        ProactivityWrapLayout(spacing: dp(8)) {
            ForEach(starters, id: \.self) { starter in
                let added = current.localizedCaseInsensitiveContains(starter)
                Button {
                    Haptics.play(.selection)
                    onTap(starter)
                } label: {
                    HStack(spacing: dp(4)) {
                        Image(systemName: added ? "checkmark" : "plus")
                            .font(Font.hq(.caption2, weight: .semibold))
                        Text(starter)
                            .font(Font.hq(.footnote, weight: .medium))
                    }
                    .foregroundStyle(added ? Color.hqLabel2 : Color.hqTintText)
                    .padding(.horizontal, dp(10))
                    .padding(.vertical, dp(6))
                    .background(
                        Capsule().fill(added ? Color.hqFill3.opacity(0.56) : Color.hqFill3)
                    )
                }
                .buttonStyle(.plain)
                .disabled(added)
            }
        }
        .padding(.vertical, dp(4))
    }
}

// MARK: - 6. Advanced

/// [proactivity-080] Put Overdue Items First and the plugin's finer settings, so the web page's Settings tab isn't
/// needed inside HQ. Each row is a plugin setting saved through the same queue as the main page.
struct ProactivityAdvancedPage: View {
    @Bindable var model: ProactivityBetaModel

    var body: some View {
        List { Group {
            if let status = model.status {
                Section {
                    let overdueHelp = status.isObserveOnly ? "Turn on Speak Up first." : "Marks overdue items time-sensitive and brings them up first."
                    toggle(ProactivityBeta.overdueFirstTitle, symbol: "exclamationmark.circle",
                           hint: overdueHelp,
                           isOn: status.overdueFirst, id: "proactivity.overdue-first") { next in
                        model.setOverdueFirst(next)
                    }
                    .disabled(status.isObserveOnly)
                } header: {
                    HQSectionLabel { Text("Check-Ins") }
                } footer: {
                    // Saves and errors from every row on this page show here, at the top, where they are seen.
                    ProactivitySectionFooter(model: model, place: .advanced) {
                        HQSectionFooter {
                            Text(status.isObserveOnly ? "Turn on Speak Up first." : "Marks overdue items time-sensitive and brings them up first.")
                        }
                    }
                }

                Section {
                    toggle("Go One Step Further in Chats", symbol: "sparkles",
                           hint: "Does the one obvious read-only check in its reply instead of only suggesting it.",
                           isOn: status.inTurnEnabled, id: "proactivity.in-turn") { next in
                        model.set("in_turn_enabled", .bool(next), at: .advanced) { $0.inTurnEnabled = next }
                    }
                    stepper("Open Items per Message", symbol: "list.number",
                            hint: "The most it brings into one ordinary reply",
                            value: status.maxContextLoops, range: 0...8, key: "max_context_loops") { status, next in
                        status.maxContextLoops = next
                    }
                    toggle("Notice Repeated Requests", symbol: "repeat",
                           hint: "Suggests turning something you ask for again and again into a skill or a scheduled job.",
                           isOn: status.patternDetection, id: "proactivity.pattern-detection") { next in
                        model.set("pattern_detection_enabled", .bool(next), at: .advanced) { $0.patternDetection = next }
                    }
                } header: {
                    HQSectionLabel { Text("In Chats") }
                } footer: {
                    HQSectionFooter {
                        Text("Controls read-only follow-ups, how many open items enter an ordinary reply, and repeated-request suggestions.")
                    }
                }

                Section {
                    toggle("Hourly Chat Check", symbol: "clock.arrow.circlepath",
                           hint: "Reads new messages each hour to keep open items current. It never posts.",
                           isOn: status.idleSweepEnabled, id: "proactivity.idle-sweep") { next in
                        model.set("idle_sweep_enabled", .bool(next), at: .advanced) { $0.idleSweepEnabled = next }
                    }
                    toggle("Let the Hourly Check Use a Small Model", symbol: "cpu",
                           hint: "Off: fixed rules only, at no model cost.",
                           isOn: status.allowLLMInSweep, id: "proactivity.sweep-model") { next in
                        model.set("allow_llm_in_sweep", .bool(next), at: .advanced) { $0.allowLLMInSweep = next }
                    }
                    .disabled(!status.idleSweepEnabled)
                    toggle("Read Your Recent 1:1 Chats", symbol: "bubble.left.and.bubble.right",
                           hint: "Private chats with \(model.botName). Never group chats, scheduled jobs or helper agents.",
                           isOn: status.scanRecentChats, id: "proactivity.scan-chats") { next in
                        model.set("scan_recent_chats", .bool(next), at: .advanced) { $0.scanRecentChats = next }
                    }
                    ProactivityChoiceRow(
                        label: "Initial Chat Lookback",
                        symbol: "clock",
                        hint: "How far back the first scan reads",
                        id: "proactivity.lookback",
                        selection: status.scanLookbackHours,
                        options: ProactivityBeta.lookbackChoices(including: status.scanLookbackHours),
                        title: { ProactivityBeta.lookbackWords($0) }
                    ) { next in
                        model.set("scan_lookback_hours", .number(Double(next)), at: .advanced) { $0.scanLookbackHours = next }
                    }
                    stepper("Days Before a Stale Nudge", symbol: "hourglass",
                            hint: "How long something you’re waiting on sits quiet before a check-in mentions it",
                            value: status.staleWaitingDays, range: 1...30, key: "stale_waiting_days") { status, next in
                        status.staleWaitingDays = next
                    }
                } header: {
                    HQSectionLabel { Text("Hourly Chat Check") }
                } footer: {
                    HQSectionFooter {
                        Text("Reads new 1:1 chats with \(model.botName) each hour to keep open items current without posting. With the small model off, it uses fixed rules only.")
                    }
                }

                Section {
                    let cliHelp = "Lets check-ins run a few read-only command-line tools. Never a shell, never a write."
                    toggle(ProactivityBeta.readMailCalendarTitle, symbol: "terminal",
                           hint: cliHelp,
                           isOn: status.cliReadEnabled, id: "proactivity.cli-read") { next in
                        model.set("cli_read_enabled", .bool(next), at: .advanced) { $0.cliReadEnabled = next }
                    }
                } header: {
                    HQSectionLabel { Text("Reading") }
                } footer: {
                    HQSectionFooter {
                        Text("Lets check-ins run a few read-only command-line tools. Never a shell, never a write.")
                    }
                }

                teammateSection(status)
            }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)
        .hqGroupedPage()
        .listStyle(.insetGrouped)
        .animation(HQMotion.swiftUI(.easeInOut(duration: 0.2)), value: model.feedback)
        .accessibilityIdentifier("settings.proactivity-advanced-page")
    }

    /// Teammate Bots (`watch_bots`): the other bots whose unanswered reports its check-ins read. None picked: the main
    /// bot reads every other bot (What It May Read › Your Other Bots), another bot reads only itself.
    @ViewBuilder
    private func teammateSection(_ status: ProactivityBeta.Status) -> some View {
        let others = model.botChoices.filter { $0.id != model.profile }
        if !others.isEmpty {
            Section {
                ForEach(others, id: \.id) { bot in
                    let picked = status.watchBots.contains(bot.id)
                    Toggle(isOn: Binding(get: { picked }, set: { next in
                        Haptics.play(.selection)
                        var names = status.watchBots.filter { $0 != bot.id }
                        if next { names.append(bot.id) }
                        model.set("watch_bots", .array(names.map(JSONValue.string)), at: .advanced) { $0.watchBots = names }
                    })) {
                        SettingsRowLabel(title: bot.name, systemImage: "person.crop.rectangle")
                    }
                    .accessibilityIdentifier("proactivity.teammate.\(bot.id)")
                }
            } header: {
                HQSectionLabel { Text("Teammate Bots") }
            } footer: {
                HQSectionFooter {
                    Text(model.isMainBot
                         ? "None picked: it reads all your other bots while Your Other Bots is on. Pick some to read only those."
                         : "None picked: it reads only \(model.botName). Pick bots to include your chats with them and their unanswered reports.")
                }
            }
        }
    }

    private func toggle(_ title: String, symbol: String, hint: String, isOn: Bool, id: String,
                        set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { next in
            Haptics.play(.selection)
            set(next)
        })) {
            SettingsRowLabel(title: title, systemImage: symbol)
        }
        .accessibilityHint(hint)
        .help(hint)
        .accessibilityIdentifier(id)
    }

    private func stepper(_ title: String, symbol: String, hint: String, value: Int, range: ClosedRange<Int>, key: String,
                         apply: @escaping (inout ProactivityBeta.Status, Int) -> Void) -> some View {
        Stepper(value: Binding(get: { value }, set: { next in
            Haptics.play(.selection)
            model.set(key, .number(Double(next)), at: .advanced, debounceMs: 400) { apply(&$0, next) }
        }), in: range) {
            HStack(spacing: dp(10)) {
                SettingsRowLabel(title: title, systemImage: symbol)
                Spacer(minLength: 8)
                Text("\(value)").foregroundStyle(Color.hqLabel2).monospacedDigit()
            }
        }
        .hqMacFormRowHeight()
        .accessibilityHint(hint)
        .help(hint)
        .accessibilityIdentifier("proactivity.\(key)")
    }
}
