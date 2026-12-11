// [openclaw-look] Small pieces the Devices & Status and About & Updates pages share, built on the look kit
// (OpenClawLookKit.swift): the page head with its "Learn more" link, the notice strips, thin meters, a small line
// chart, and the words for sizes and times.

import SwiftUI
import UIKit

// MARK: - Words

@MainActor
enum OpenClawGatewayText {
    /// "14 GB", "410 GB", "1.2 GB": sizes the way the web page writes them (1024-based).
    static func bytes(_ value: Double) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: Int64(max(0, value)))
    }

    /// "14 / 32 GB": used of total, the unit written once when both share it.
    static func usedOfTotal(used: Double, total: Double) -> String {
        let usedText = bytes(used)
        let totalText = bytes(total)
        guard let space = totalText.lastIndex(of: " ") else { return "\(usedText) / \(totalText)" }
        let unit = String(totalText[space...])
        let shortUsed = usedText.hasSuffix(unit) ? String(usedText.dropLast(unit.count)) : usedText
        return "\(shortUsed) / \(totalText)"
    }

    /// "load 1.1 · 14 / 32 GB · 212 GB free".
    static func hostStatsLine(_ stats: OpenClawGatewayControlModel.HostStats) -> String? {
        var parts: [String] = []
        if let load = stats.load { parts.append(String(format: "load %.1f", load)) }
        if stats.memoryTotal > 0 {
            parts.append(usedOfTotal(used: stats.memoryTotal - stats.memoryFree, total: stats.memoryTotal))
        }
        if let free = stats.diskAvailable { parts.append("\(bytes(free)) free") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "3d 6h", "5h 12m", "9m", "40s".
    static func span(seconds: Int) -> String {
        let total = max(0, seconds)
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
        if minutes > 0 { return "\(minutes)m" }
        return "\(total)s"
    }

    /// "2m ago", "5h ago", "12d ago".
    static func ago(ms: Int, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince1970 - Double(ms) / 1000)
        if seconds < 45 { return "just now" }
        return "\(shortSpan(seconds: seconds)) ago"
    }

    /// One unit only: "12d", "5h", "2m".
    static func shortSpan(seconds: Int) -> String {
        let total = max(0, seconds)
        if total >= 86_400 { return "\(total / 86_400)d" }
        if total >= 3_600 { return "\(total / 3_600)h" }
        if total >= 60 { return "\(total / 60)m" }
        return "\(total)s"
    }

    /// A day and time for a list ("Oct 12, 18:20").
    static func stamp(ms: Int) -> String {
        Date(timeIntervalSince1970: Double(ms) / 1000).formatted(date: .abbreviated, time: .shortened)
    }

    /// A long id cut in the middle: "dev_4f2a…c81e".
    static func shortId(_ id: String) -> String {
        id.count > 18 ? "\(id.prefix(8))…\(id.suffix(4))" : id
    }
}

// MARK: - Page head

/// A page's head with the web page's "Learn more" link at the end of its one line.
struct OpenClawGatewayHead<Actions: View>: View {
    var title: String
    var subtitle: String?
    var learnMore: URL?
    @ViewBuilder var actions: Actions

    private var line: AttributedString? {
        guard let subtitle else { return nil }
        var text = AttributedString(subtitle)
        if let learnMore {
            var link = AttributedString(" Learn more")
            link.link = learnMore
            text.append(link)
        }
        return text
    }

    var body: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(title)
                    .font(Font.hq(DeviceWord.isMac ? .title3 : .title2, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityAddTraits(.isHeader)
                if let line {
                    Text(line)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .tint(OCColor.accentText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: dp(8)) { actions }
        }
    }
}

/// A named section as OpenClaw's own pages draw it: the name with its one grey line ABOVE the card (the kit's
/// `OCSection` puts its hint under the card), a trailing mark or control at the right, then the card.
struct OpenClawGatewaySection<Trailing: View, Content: View>: View {
    var title: String
    var hint: String?
    var count: Int?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(_ title: String, hint: String? = nil, count: Int? = nil,
         @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.hint = hint
        self.count = count
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .bottom, spacing: dp(8)) {
                VStack(alignment: .leading, spacing: dp(2)) {
                    OCLabel(title, count: count)
                    if let hint { OCHint(hint) }
                }
                Spacer(minLength: 0)
                trailing
            }
            // The same inset the kit gives a section's name, so names line up with OCSection's on other pages.
            .padding(.horizontal, dp(OCLook.on ? 2 : 16))
            content
        }
    }
}

extension OpenClawGatewaySection where Trailing == EmptyView {
    init(_ title: String, hint: String? = nil, count: Int? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, hint: hint, count: count, trailing: { EmptyView() }, content: content)
    }
}

/// The saved / failed strips above a page's head.
struct OpenClawGatewayBanners: View {
    var notice: String?
    var error: String?

    var body: some View {
        if let notice { OCNotice(notice, tone: .ok) }
        if let error { OCNotice(error, tone: .bad) }
    }
}

/// The round arrow that reloads a page, for a page's head.
struct OpenClawGatewayRefreshButton: View {
    var busy: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
        }
        .ocButton(iconOnly: true)
        .disabled(busy)
        .accessibilityLabel("Refresh")
    }
}

// MARK: - Meters and charts

/// A thin bar: how full something is, in the tone its level earns.
struct OpenClawGatewayBar: View {
    /// 0…1.
    var fraction: Double
    var tone: OCTone

    var body: some View {
        let part = min(1, max(0, fraction))
        Capsule()
            .fill(OCColor.divider)
            .frame(height: dp(3))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(tone == .neutral ? OCColor.accent : tone.color)
                        .frame(width: max(dp(3), proxy.size.width * part))
                }
            }
            .accessibilityHidden(true)
    }
}

/// A small label over a thin bar (a device's load, memory or free disk).
struct OpenClawGatewayMeter: View {
    var label: String
    var fraction: Double
    var tone: OCTone
    var spoken: String

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            Text(label)
                .font(Font.hqSystem(.caption2, design: .monospaced))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            OpenClawGatewayBar(fraction: fraction, tone: tone)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// Green, then amber, then red as a share fills (the web page's steps).
    static func tone(_ fraction: Double, warn: Double = 0.8, bad: Double = 0.9) -> OCTone {
        fraction < warn ? .ok : (fraction < bad ? .warn : .bad)
    }
}

/// The three bars of one machine: load, memory, free disk.
struct OpenClawHostMeters: View {
    var stats: OpenClawGatewayControlModel.HostStats

    var body: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            if let load = stats.load, let share = stats.loadFraction {
                OpenClawGatewayMeter(
                    label: String(format: "load %.1f", load),
                    fraction: share,
                    tone: OpenClawGatewayMeter.tone(share, warn: 0.7, bad: 1.0),
                    spoken: "Load \(String(format: "%.1f", load)) on \(stats.cpuCount) cores"
                )
            }
            if let share = stats.memoryFraction {
                let line = OpenClawGatewayText.usedOfTotal(used: stats.memoryTotal - stats.memoryFree, total: stats.memoryTotal)
                OpenClawGatewayMeter(label: line, fraction: share, tone: OpenClawGatewayMeter.tone(share), spoken: "Memory \(line) used")
            }
            if let share = stats.diskFraction, let free = stats.diskAvailable {
                let line = "\(OpenClawGatewayText.bytes(free)) free"
                OpenClawGatewayMeter(label: line, fraction: share, tone: OpenClawGatewayMeter.tone(share), spoken: "Disk \(line)")
            }
        }
    }
}

/// A line over a soft fill: the last readings of one figure.
struct OpenClawGatewaySparkline: View {
    var samples: [Double]
    /// The chart's top never sits lower than this, so small numbers do not fill the box.
    var floorMax: Double = 0
    var tone: OCTone = .accent

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let points = Self.points(samples, floorMax: floorMax, size: size)
            ZStack {
                if points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: size.height))
                        for point in points { path.addLine(to: point) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: size.height))
                        path.closeSubpath()
                    }
                    .fill(tone.color.opacity(0.12))
                    Path { path in
                        path.move(to: points[0])
                        for point in points.dropFirst() { path.addLine(to: point) }
                    }
                    .stroke(tone.color, style: StrokeStyle(lineWidth: dp(1.5), lineCap: .round, lineJoin: .round))
                } else {
                    Rectangle().fill(OCColor.divider).frame(height: HQShape.hairline)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private static func points(_ samples: [Double], floorMax: Double, size: CGSize) -> [CGPoint] {
        guard samples.count > 1, size.width > 0, size.height > 0 else { return [] }
        let top = max(floorMax, samples.max() ?? 0, 0.0001)
        let step = size.width / CGFloat(samples.count - 1)
        return samples.enumerated().map { index, value in
            let share = CGFloat(min(1, max(0, value / top)))
            return CGPoint(x: CGFloat(index) * step, y: size.height - share * (size.height - 2) - 1)
        }
    }
}

/// A fold's own line inside a card or a row: a small triangle and its words; the rows it opens come under it.
struct OpenClawGatewayDisclosure: View {
    var title: String
    @Binding var isOpen: Bool

    var body: some View {
        Button {
            if HQMotion.reduced { isOpen.toggle() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { isOpen.toggle() } }
        } label: {
            HStack(spacing: dp(6)) {
                Image(systemName: "arrowtriangle.right.fill")
                    .font(Font.hq(.caption2))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .accessibilityHidden(true)
                Text(title).font(Font.hq(.footnote))
            }
            .foregroundStyle(Color.hqLabel2)
            .padding(.vertical, dp(4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? "Open" : "Closed")
    }
}

/// The sheet that names a device: "Edit alias", with the gateway's 64-character limit.
struct OpenClawAliasSheet: View {
    var name: String
    @Binding var draft: String
    var busy: Bool
    /// The gateway's answer when it refused the name.
    var error: String? = nil
    var onCancel: () -> Void
    var onSave: (String) -> Void

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            OCPage {
                OCFieldGroup("Alias for \(name)", hint: "Shown instead of the device's hostname on this Gateway. Up to 64 characters.") {
                    TextField("Device name", text: $draft)
                        .ocField()
                        .accessibilityIdentifier("openclaw.devices.alias.field")
                }
                if trimmed.count > 64 {
                    OCNotice("This name is longer than 64 characters.", tone: .warn)
                }
                if let error {
                    OCNotice(error, tone: .bad)
                }
            }
            .navigationTitle("Edit alias")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(String(trimmed.prefix(64))) }
                        .disabled(trimmed.isEmpty || trimmed.count > 64 || busy)
                }
            }
        }
    }
}
