// Settings › About (spec 1x-settings §3.8, `S/about-dispatch.tsx:46-88`): this app's version, the gateway's Hermes
// version, Support, Privacy Policy (in-app Safari), the open-source licences, Diagnostics, Send Performance Logs to Your
// Computer (`perf-log.ts`, default on: it controls `LogUploader`), Detailed Logging (default on: `AppLog.trace`) and Mark a Slow Moment (the web still says "Mark a
// Janky Moment"; UX study #71 chose plain words here).

import SwiftUI
import UIKit

final class AboutController: UIHostingController<HQScaledRoot<AboutView>> {
    /// `reveal`: a row a search result leads to ("about.perf-log", "about.detailed-log", "about.mark"), scrolled to and
    /// marked as the root's rows are.
    init(services: any AppServices, router: SettingsRouter, reveal: String? = nil) {
        super.init(rootView: HQScaledRoot(AboutView(services: services, router: router, reveal: reveal)))
        title = "About"
        navigationItem.largeTitleDisplayMode = .never
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

struct AboutView: View {
    let services: any AppServices
    let router: SettingsRouter
    /// [macpass-settings2] The row a search result opened About for: Detailed Logging and Send Performance Logs opened
    /// About and left the person to find the row. Marked for a moment, as the root's rows are (`RevealMark`).
    var reveal: String? = nil
    @State private var revealed: String?
    @State private var revealDone = false
    @State private var perfLog = LogUploader.isEnabled
    @State private var detailed = AppLog.detailed
    @State private var marked = false

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        ScrollViewReader { proxy in
        List { Group {
            let gatewayVersion = (services as? SettingsServices)?.gatewayVersion ?? "Unavailable"
            Section {
                InfoRow("Version", value: Self.appVersion)
                InfoRow("Hermes on Your Gateway", value: gatewayVersion)
            } header: { HQSectionLabel {
                Text(AppIdentity.current.displayName)
            } } footer: { HQSectionFooter {
                Text("Your personal agent, based on Hermes Agent by Nous Research (MIT).")
            } }
            .hqFormGroup([("Version", Self.appVersion), ("Hermes on Your Gateway", gatewayVersion)])
            Section {
                NavRow(title: "What’s New") {
                    WhatsNewCoordinator.shared.showWhatsNew(from: router.presenter)
                }
                .accessibilityIdentifier("about.whats-new")
                .revealRow("about.whats-new", revealed)
                if WhatsNewGate.supportsReviewScreen(isMac: DeviceWord.isMac) {
                    NavRow(title: "Rate HQ") {
                        WhatsNewCoordinator.shared.showReview(from: router.presenter)
                    }
                    .accessibilityIdentifier("about.rate")
                    .revealRow("about.rate", revealed)
                }
                LinkRow(title: "Support", url: URL(string: "https://gethermeshq.com/support")!)
                LinkRow(title: "Privacy Policy", url: URL(string: "https://gethermeshq.com/privacy")!)
                NavRow(title: "Open-Source Licenses") {
                    router.push("Open-Source Licenses", LicensesView(router: router))
                }
                .accessibilityIdentifier("about.licenses")
            }
            let isOpenClaw = services.account?.isOpenClaw == true
            Section {
                NavRow(title: "Diagnostics") {
                    router.push("Diagnostics", DiagnosticsView(services: services, router: router))
                }
                .accessibilityIdentifier("about.diagnostics")
                if !isOpenClaw {
                    Toggle(isOn: Binding(get: { perfLog }, set: { on in
                        Haptics.play(.selection)
                        perfLog = on
                        LogUploader.shared.setEnabled(on)
                        AppLog.note("settings", "performance logs \(on ? "on" : "off")")
                    })) {
                        Text("Send Performance Logs to Hermes").foregroundStyle(Color.hqLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // [mac] Stress test 2026-10-28 round 8: the form's one row height (this one-line switch row was 67 pt
                    // against Diagnostics' 53).
                    .padding(.vertical, DeviceWord.isMac ? 0 : dp(4))
                    .hqMacFormRowHeight()
                    .accessibilityIdentifier("about.perf-log")
                    .revealRow("about.perf-log", revealed)
                }
                // Detailed Logging writes this device's own log (Diagnostics' Share Logs), whether or not anything is sent,
                // so it is always here (it was hidden, and still on, while Send Performance Logs was off).
                // Uniform 1-line rows in Troubleshooting: explanations live in the section footer and Mac tooltips.
                let detailedHelp = "Every request, reply step and send, in this \(DeviceWord.name)’s log, so problems can be traced afterwards."
                Toggle(isOn: Binding(get: { detailed }, set: { on in
                    Haptics.play(.selection)
                    detailed = on
                    AppLog.setDetailed(on)
                })) {
                    Text("Detailed Logging").foregroundStyle(Color.hqLabel)
                }
                .padding(.vertical, DeviceWord.isMac ? 0 : dp(4))
                .hqMacFormRowHeight()
                .accessibilityHint(detailedHelp)
                .help(detailedHelp)
                .accessibilityIdentifier("about.detailed-log")
                .revealRow("about.detailed-log", revealed)
                if perfLog, !isOpenClaw {
                    let markHelp = "Flags this moment in the log on \(HostWord.phrase)."
                    if DeviceWord.isMac {
                        HStack(spacing: dp(12)) {
                            Text("Performance Log").foregroundStyle(Color.hqLabel)
                            Spacer(minLength: 12)
                            Button(marked ? "Marked" : SettingsSearch.markLabel, action: markMoment)
                                .hqMacBordered()   // [mac] Stress test 2026-10-28 #55 (round 6): the Mac push button
                                .accessibilityIdentifier("about.mark")
                        }
                        .hqMacFormRowHeight()
                        .accessibilityHint(markHelp)
                        .help(markHelp)
                        .revealRow("about.mark", revealed)
                    } else {
                        Button(action: markMoment) {
                            Text(marked ? "Marked" : SettingsSearch.markLabel).foregroundStyle(Color.hqTint)
                        }
                        .accessibilityHint(markHelp)
                        .accessibilityIdentifier("about.mark")
                        .revealRow("about.mark", revealed)
                    }
                }
            } header: { HQSectionLabel {
                // Stress test 2026-10-28 round 7 (both): the header said "Diagnostics" right above the Diagnostics row.
                Text("Troubleshooting")
            } } footer: { HQSectionFooter {
                if isOpenClaw {
                    Text("Detailed logs stay on this \(DeviceWord.name) until you share them from Diagnostics.")
                } else {
                    let base = "Timings and connection events go only to \(HostWord.phrase), never anyone else, with no message content. Detailed Logging records requests and replies in this \(DeviceWord.name)’s own log."
                    Text(perfLog ? "\(base) Mark a Slow Moment flags this moment in the log." : base)
                }
            } }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)   // [mac] Stress test 2026-10-28 #8, #53: the readable width, one inset, small switches
        .hqGroupedPage()   // [desktoplook] the page follows the skin
        .listStyle(.insetGrouped)
        .environment(\.openURL, LinkOpener.openURLAction)   // [links-browser]
        .task {
            guard let reveal, !revealDone else { return }
            revealDone = true
            try? await Task.sleep(for: .milliseconds(250))   // the page in place before it scrolls
            revealed = reveal
            HQMotion.withAnimation { proxy.scrollTo(reveal, anchor: .center) }
            try? await Task.sleep(for: .seconds(1.4))
            revealed = nil
        }
        }
    }

    private func markMoment() {
        AppLog.note("mark", "janky moment marked")
        LogUploader.shared.markMoment()
        Haptics.play(.success)
        marked = true
        HQAnnounce.say("Marked")   // UX study #71: the 2 s "Marked" is heard, not only seen
        Task {
            try? await Task.sleep(for: .seconds(2))
            marked = false
        }
    }
}

/// A link out of the app: the Safari view on the iPhone, or the browser Settings › Open Links In chose.
struct LinkRow: View {
    var title: String
    var url: URL
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(url)
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.hqLabel)
                Spacer()
                Image(systemName: "arrow.up.forward")
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
            }
            // [mac] Stress test 2026-10-28 round 7: the form's one row height on the Mac (the 4 pt made Support and
            // Privacy Policy about 52 px against Version's 45).
            .padding(.vertical, DeviceWord.isMac ? 0 : dp(4))
        }
        .hqMacFormRowHeight()   // [mac] Stress test 2026-10-28 round 8
        .accessibilityHint(hint)
    }

    /// [macpass-settings2] The help said "in Safari" on the Mac whatever browser opens it (Settings › Open Links In,
    /// or the Mac's default browser): now the one that will.
    private var hint: String {
        let host = url.host() ?? "the page"
        if case .inApp = LinkOpener.choice { return "Opens \(host) in the app." }
        return "Opens \(host) in \(LinkOpener.outsideTitle.replacingOccurrences(of: "Open in ", with: ""))."
    }
}

/// Settings › About › Open-Source Licenses ([morepages] docs/spec/3x-morepages.md §7): the intro, then one row per
/// notice (name over "version · license"); a row pushes its text. The list is `licenses.json`, generated by
/// scripts/licenses.py, read when the page opens.
struct LicensesView: View {
    let router: SettingsRouter
    @State private var notices: [LicenseNotice]?
    @State private var failed = false

    static func reflow(_ text: String) -> String { LicenseNotices.reflow(text) }

    var body: some View {
        List { Group {
            Section {
                if let notices {
                    ForEach(notices) { notice in
                        Button {
                            router.push(notice.name, LicenseTextView(notice: notice))
                        } label: {
                            HStack(spacing: dp(12)) {
                                VStack(alignment: .leading, spacing: dp(2)) {
                                    Text(notice.name).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    if !notice.meta.isEmpty {
                                        Text(notice.meta).font(Font.hqDetail).foregroundStyle(Color.hqDetail)
                                    }
                                }
                                Spacer(minLength: 12)
                                SettingsChevron()  // [mac] Stress test 2026-10-28 #51: no › on the Mac
                            }
                            .hqRowPadding(4)   // [mac] Stress test 2026-10-28 round 9: the list's one room on the Mac
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("license-row-\(notice.name)")
                    }
                } else if failed {
                    Text(LicenseNotices.failure).foregroundStyle(Color.hqLabel2).padding(.vertical, dp(12))
                        .accessibilityIdentifier("licenses.failed")
                } else {
                    HQDelayedProgressView(label: "Loading…", labelFont: Font.hq(.body))
                        .hqRowPadding(4)   // [mac] Stress test 2026-10-28 round 9: the list's one room on the Mac
                }
            } header: { HQSectionLabel {
                Text(LicenseNotices.intro)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                    .textCase(nil)
                    .padding(.bottom, dp(8))
                    .accessibilityIdentifier("licenses.intro")
            } }
        }.hqMacSettingsRowInsets() }
        .hqMacForm(settings: true)   // [mac] Stress test 2026-10-28 #8, #53: the readable width, one inset, small switches
        .hqGroupedPage()   // [desktoplook] the page follows the skin
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("licenses.list")
        .task {
            guard notices == nil else { return }
            if let loaded = await LicenseNotices.load() { notices = loaded } else { failed = true }
        }
    }
}

/// One notice's text, re-flowed so the system wraps it.
struct LicenseTextView: View {
    let notice: LicenseNotice
    @State private var text: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: dp(12)) {
                if !notice.meta.isEmpty {
                    Text(notice.meta).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                }
                Text(text ?? "")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("license.text")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DeviceWord.isMac ? 0 : dp(20))
            .padding(.vertical, dp(16))
        }
        // [macpass-settings2] On the Mac the text ran the whole pane (~760 pt lines, from the sidebar's edge) while the
        // list it opened from is the centred readable column: the same column now.
        .hqMacReadableColumn()
        .background(Color.hqGroupedPage)
        .task {
            let raw = notice.text
            text = await Task.detached { LicenseNotices.reflow(raw) }.value
        }
    }
}

/// Settings › About › Share Logs: the Logs folder (app log, crash records, iOS crash reports) as one zip.
enum LogSharing {
    static func summary() -> String {
        let records = DiagnosticLog.shared.crashRecords()
        guard let last = records.first else {
            return "The app keeps a log of what it did and any crashes, on this \(DeviceWord.name) only. No messages or passwords are in it."
        }
        let date = (try? last.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "recently"
        return "\(records.count) crash record\(records.count == 1 ? "" : "s"); latest \(date). Share them with the developer. No messages or passwords are in the log."
    }

    /// A zip still being made: a second tap waits for it rather than making another.
    @MainActor private static var making = false

    /// `anchor`: the tapped button's frame in window coordinates, where the iPad's and the Mac's popover points (the
    /// middle of the page when it isn't known; it had sat in the page's top-left corner).
    @MainActor static func share(from presenter: UIViewController?, anchor: CGRect = .zero) {
        guard let presenter, !making else { return }
        AppLog.note("screen", "share logs")
        making = true
        let folder = DiagnosticLog.shared.directory
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "logs-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        let out = tempDir
            .appendingPathComponent("\(AppIdentity.current.displayName) Logs \(DiagnosticLog.fileStamp(Date())).zip")
        Task { @MainActor [weak presenter] in
            // Zipped off the main thread (the folder holds a few megabytes; the app froze while it was made).
            let zip = await Task.detached(priority: .userInitiated) { () -> URL? in
                DiagnosticLog.shared.flush()
                try? FileManager.default.createDirectory(
                    at: tempDir,
                    withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.complete]
                )
                return zipped(folder, to: out)
            }.value
            making = false
            guard let presenter, presenter.view.window != nil else {
                try? FileManager.default.removeItem(at: tempDir)
                return
            }
            if zip == nil { try? FileManager.default.removeItem(at: tempDir) }
            let items: [Any] = zip.map { [$0] } ?? [DiagnosticLog.shared.tail()]
            let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
            if zip != nil {
                sheet.completionWithItemsHandler = { _, _, _, _ in
                    try? FileManager.default.removeItem(at: tempDir)
                }
            }
            if let popover = sheet.popoverPresentationController, let view = presenter.view {
                popover.sourceView = view
                let button = anchor.isEmpty ? .null : view.convert(anchor, from: nil)
                if button.isNull || !view.bounds.intersects(button) {
                    popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
                    popover.permittedArrowDirections = []
                } else {
                    popover.sourceRect = button
                }
            }
            presenter.present(sheet, animated: true)
        }
    }

    /// The Logs folder as one zip at `out`, or nil when it couldn't be made.
    nonisolated private static func zipped(_ folder: URL, to out: URL) -> URL? {
        var zip: URL?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &error) { url in
            try? FileManager.default.removeItem(at: out)
            if (try? FileManager.default.copyItem(at: url, to: out)) != nil {
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: out.path)
                zip = out
            }
        }
        return zip
    }
}
