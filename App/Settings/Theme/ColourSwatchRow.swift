// [message-colour] [bot-colour] A row of colour swatches with the system's colour well at its end: Settings › Chat
// Bubbles › Colour (your messages everywhere) and Bot Info › Settings › Colour (your messages in one bot's chat).
// Each swatch is drawn in the colour a message gets: a colour is deepened until its text reads
// (`ThemeResolver.paintMessage`).

import SwiftUI

/// One choice in the row.
struct ColourSwatch: Identifiable, Hashable {
    /// What the choice is stored as ("theme" for the theme's own).
    var id: String
    var title: String
    /// The message colour the swatch is drawn in; nil for a choice with no one colour (Bot's Face), drawn plain.
    var colour: MessageColour?
    /// A mark that tells the choice apart from a named colour of the same shade, shown until it is picked.
    var symbol: String?

    init(id: String, title: String, colour: MessageColour?, symbol: String? = nil) {
        self.id = id
        self.title = title
        self.colour = colour
        self.symbol = symbol
    }

    /// A choice of Chat Bubbles › Colour.
    init(_ colour: MessageColour) {
        id = colour.swatchID
        title = colour.title
        self.colour = colour == .botFace ? nil : colour
        symbol = colour == .theme ? "paintpalette.fill" : colour == .botFace ? "face.smiling" : nil
    }
}

struct ColourSwatchRow: View {
    /// Optional dynamic-vs-custom mode strip rendered above the hue swatches (e.g. Theme | Bot's Face | Custom).
    struct ModeStrip {
        var options: [(title: String, value: String)]
        var selected: String
        var pick: (String) -> Void
    }

    var title: String
    /// The picked choice's name, on the title's line.
    var value: String
    /// The theme the swatches are drawn in.
    var state: ThemeState
    var swatches: [ColourSwatch]
    /// The picked swatch's id; "custom" for a colour from the well.
    var picked: String
    /// The custom colour picked, if one is.
    var custom: UInt32?
    /// Optional segmented mode strip separating dynamic modes from literal color swatches.
    var modeStrip: ModeStrip? = nil
    /// The start of each swatch's accessibility identifier.
    var identifier: String
    var pick: (ColourSwatch) -> Void
    var pickCustom: (UInt32) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var draft: Color?
    @State private var pending: Task<Void, Never>?

    private static let size: CGFloat = MacIdiom.pt(28)

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(Color.hqLabel)
                Spacer(minLength: 8)
                Text(value).foregroundStyle(Color.hqLabel2).accessibilityIdentifier("\(identifier)Name")
            }
            .accessibilityHidden(true)   // each swatch says its own name
            if let modeStrip {
                HQSegmentedPicker(title, options: modeStrip.options,
                                  selection: Binding(get: { modeStrip.selected }, set: { next in
                                      guard next != modeStrip.selected else { return }
                                      Haptics.play(.selection)
                                      pending?.cancel()
                                      draft = nil
                                      modeStrip.pick(next)
                                  }), ticks: false, wholeLabels: true)
                    .labelsHidden()
                    .accessibilityIdentifier("\(identifier).mode")
            }
            // One row where they all fit (the Mac, the iPad); on the iPhone two centered, even rows (5×2 in Chat Bubbles,
            // 6×2 in Bot Info). The system's colour well is a circle on the iPhone and a wider pill on the Mac.
            let columns = (swatches.count + 1) <= 10 ? 5 : 6
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    ForEach(swatches) { swatch($0); Spacer(minLength: 8) }
                    well
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .center), count: columns),
                          alignment: .center, spacing: dp(10)) {
                    ForEach(swatches) { swatch($0) }
                    well
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    /// The bubble and its text for `colour` in the theme and appearance on show; a plain chip for no colour.
    private func look(_ colour: MessageColour?) -> (fill: Color, ink: Color) {
        guard let colour else { return (Color.hqBotBubble, Color.hqLabel) }
        var probe = state
        probe.messageColour = colour
        // [Mac UI check 2026-11-13] The Desktop Look keeps its own box whatever the colour (`appliedMessageColour`), so
        // there all nine swatches came out its one near-black fill: each is drawn as the iOS look paints it instead.
        probe.desktopLook = false
        let tokens = ThemeResolver.resolve(probe).tokens(dark: scheme == .dark)
        return (Color(uiColor: tokens.meBubble.uiColor), Color(uiColor: tokens.meText.uiColor))
    }

    private func swatch(_ swatch: ColourSwatch) -> some View {
        let on = picked == swatch.id
        let look = look(swatch.colour)
        return Button {
            guard !on else { return }
            Haptics.play(.selection)
            pending?.cancel()
            draft = nil
            pick(swatch)
        } label: {
            Circle().fill(look.fill)
                .frame(width: Self.size, height: Self.size)
                // [Mac AAA 2026-11-16] A choice with no one colour (Bot's Face) is the reply bubble's own fill, which in
                // dark is the card's: it read as a stray speck. A hairline gives it the swatch's shape.
                .overlay { if swatch.colour == nil { Circle().strokeBorder(Color.hqLabel3, lineWidth: HQShape.hairline) } }
                .overlay {
                    Image(systemName: on ? "checkmark" : swatch.symbol ?? "checkmark")
                        .font(.system(size: dp(12), weight: .bold))   // a11y-font-ok: a mark inside the fixed-size swatch circle
                        .foregroundStyle(look.ink)
                        .opacity(on || swatch.symbol != nil ? 1 : 0)
                }
                .overlay { Circle().strokeBorder(Color.hqLabel, lineWidth: on ? 2 : 0).padding(-dp(4)) }
                .frame(width: Self.size + 6, height: Self.size + 6)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(swatch.title)
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityIdentifier("\(identifier).\(swatch.id)")
    }

    /// Any colour, from the system's colour panel. A drag there sends a stream of colours: the chats repaint once it
    /// rests.
    private var well: some View {
        let on = picked == "custom"
        let shown = draft ?? custom.map { Color(uiColor: RGBA(hex: $0).uiColor) } ?? look(swatches.first { $0.id == picked }?.colour ?? .theme).fill
        return ColorPicker("Custom Color", selection: Binding(get: { shown }, set: { next in
            draft = next
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard UIColor(next).getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
            func byte(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
            let hex = byte(r) << 16 | byte(g) << 8 | byte(b)
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                pickCustom(hex)
            }
        }), supportsOpacity: false)
        .labelsHidden()
        .fixedSize()
        .overlay { Capsule().strokeBorder(Color.hqLabel, lineWidth: on ? 2 : 0).padding(-dp(4)).allowsHitTesting(false) }
        .frame(minWidth: Self.size + 6, minHeight: Self.size + 6)
        .padding(.horizontal, DeviceWord.isMac ? dp(4) : 0)
        .accessibilityIdentifier("\(identifier).custom")
    }
}

extension MessageColour {
    /// [message-colour] The swatches of Chat Bubbles › Colour, in the row's order (Custom follows them).
    static let offered: [MessageColour] = [.theme, .botFace] + Preset.allCases.map(MessageColour.preset)

    /// The swatch that shows this colour: its stored name, "theme" for the theme's own, "custom" for the well.
    var swatchID: String {
        switch self {
        case .theme: "theme"
        case .custom, .face: "custom"
        case .botFace, .preset: stored ?? "theme"
        }
    }

    var customHex: UInt32? {
        if case .custom(let hex) = self { return hex }
        if case .face(let hex) = self { return hex }
        return nil
    }

    var title: String {
        switch self {
        case .theme: "Theme"
        case .botFace: "Bot’s Face"
        case .custom: "Custom"
        case .face: "Bot’s Face"
        case .preset(let preset):
            switch preset {
            case .blue: "Blue"
            case .indigo: "Indigo"
            case .purple: "Purple"
            case .pink: "Pink"
            case .red: "Red"
            case .orange: "Orange"
            case .green: "Green"
            case .teal: "Teal"
            case .graphite: "Graphite"
            }
        }
    }
}

// MARK: - Bot Info › Settings › Colour

/// [bot-colour] One bot's own message colour: what Chat Bubbles says (the default), its face, a named colour or any
/// other. Only in the iOS look: the Desktop Look keeps its own boxes.
struct BotColourSection: View {
    var bot: Bot
    @State private var choice = BotMessageColour.Choice.app

    private var account: String? { DefaultProjectFolder.activeAccount }

    static let note = "The color of your own messages in this bot’s chat. The first choice follows Settings › Chat Bubbles; the second is the color of this bot’s face."

    var body: some View {
        let state = Theme.shared.state
        if !state.desktopLook {
            Section {
                ColourSwatchRow(title: "Color", value: Self.title(choice), state: state, swatches: swatches(state),
                                picked: Self.swatchID(choice), custom: Self.customHex(choice), identifier: "bot-info.colour") { swatch in
                    set(BotMessageColour.Choice(stored: swatch.id))
                } pickCustom: { hex in
                    set(.colour(.custom(hex)))
                }
                .hqRowPadding(4)
            } header: { HQSectionLabel {
                Text("Messages")
            } } footer: { HQSectionFooter {
                Text(Self.note)
            } }
            .onAppear { choice = BotMessageColour.choice(account: account, profile: bot.id) }
        }
    }

    private func set(_ next: BotMessageColour.Choice) {
        guard next != choice else { return }
        choice = next
        BotMessageColour.set(next, account: account, profile: bot.id)
        AppLog.trace("settings", "bot message colour \(next.stored ?? "app")")
    }

    private func swatches(_ state: ThemeState) -> [ColourSwatch] {
        let face = Head.resolve(bot.head, profile: bot.id).messageColour
        // What Chat Bubbles gives this bot's chat today.
        let app = state.messageColour == .botFace ? face : state.messageColour
        return [ColourSwatch(id: "app", title: "Same as Chat Bubbles", colour: app, symbol: "bubble.left.and.bubble.right.fill"),
                ColourSwatch(id: "face", title: "Face", colour: face, symbol: "face.smiling")]
            + MessageColour.Preset.allCases.map { ColourSwatch(.preset($0)) }
    }

    static func title(_ choice: BotMessageColour.Choice) -> String {
        switch choice {
        case .app: "Chat Bubbles"
        case .face: "Face"
        case .colour(let colour): colour.title
        }
    }

    static func swatchID(_ choice: BotMessageColour.Choice) -> String {
        switch choice {
        case .app: "app"
        case .face: "face"
        case .colour(let colour): colour.swatchID
        }
    }

    static func customHex(_ choice: BotMessageColour.Choice) -> UInt32? {
        if case .colour(let colour) = choice { return colour.customHex }
        return nil
    }
}
