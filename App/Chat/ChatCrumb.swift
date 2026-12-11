// [openclaw-chat] The Mac's breadcrumb in a chat's bar on an OpenClaw gateway (owner 2026-12-08, from the Main chat
// mock-up): "otto / Main" in place of the name over its model line. The bot's name in grey, a slash, then the chat in
// strong ink: "Main" with its dot for the bot's own chat, a side chat's own title otherwise. The dot turns green while
// the bot works there (the model line said "Working…"). The chat's menu hangs from the chat's name; a click on the
// face or the bot's name still opens Bot Info or Chat Info. After it, while helpers are at work, who is in the chat:
// you, the bot, and how many helpers.
//
// One layout, two skins: the Native look draws it in the theme's own type, the OpenClaw Look in the system's, both in
// theme colours (`ChatTitleView.crumbText`). A Hermes gateway's chat, a group room and a task's page keep their titles.

import UIKit

/// What the breadcrumb says.
struct ChatCrumb: Equatable {
    /// The bot the chat is with.
    var bot: String
    /// The chat: "Main" for the bot's own chat, else its title.
    var chat: String
    var isMain: Bool
    /// A turn runs in this chat.
    var working = false
    /// Helpers at work in this chat now.
    var helpers = 0

    static let mainName = "Main"

    var helpersWords: String? {
        guard helpers > 0 else { return nil }
        return helpers == 1 ? "1 helper" : "\(helpers) helpers"
    }

    /// Read out in place of the title.
    var spoken: [String] { [bot, chat, working ? "Working" : nil, helpersWords].compactMap { $0 } }

    /// The side of the chat's dot.
    @MainActor static var dotSide: CGFloat { dp(7) }

    /// The chat's dot: Main's blue (the mock-ups' info blue in both looks, not the skin's accent), green while a turn
    /// runs; a side chat at rest has none.
    @MainActor var dotColor: UIColor? {
        working ? ChatPalette.green : (isMain ? UIColor.systemBlue : nil)
    }

    /// Everything before the chat's name: the bot, the slash, and the chat's dot (Main's, or a side chat at work).
    @MainActor func lead(font: UIFont, traits: UITraitCollection) -> NSAttributedString {
        let out = NSMutableAttributedString(string: bot, attributes: [.font: font, .foregroundColor: ChatPalette.label2])
        out.append(NSAttributedString(string: "\u{2002}/\u{2002}", attributes: [.font: font, .foregroundColor: ChatPalette.label3]))
        guard let color = dotColor?.resolvedColor(with: traits) else { return out }
        let side = Self.dotSide
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            color.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).fill()
        }
        let dot = NSTextAttachment(image: image)
        dot.bounds = CGRect(x: 0, y: ((font.capHeight - side) / 2).rounded(), width: side, height: side)
        out.append(NSAttributedString(attachment: dot))
        out.append(NSAttributedString(string: "\u{2004}", attributes: [.font: font]))
        return out
    }
}

/// Who is in the chat, after the breadcrumb: your disc, the bot's face lapping it, and the helpers' count.
final class ChatCrumbWho: UIView {
    /// The room between the breadcrumb and this.
    static var gap: CGFloat { dp(12) }
    private static var side: CGFloat { dp(18) }
    private static var lap: CGFloat { dp(5) }
    private static var ring: CGFloat { dp(2) }

    private let me = UILabel()
    private let faceRing = UIView()
    private let label = UILabel()

    /// The bot's own face (the chat's controller makes it); without one only your disc shows.
    var face: UIView? {
        didSet {
            guard face !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let face { faceRing.addSubview(face) }
            faceRing.isHidden = face == nil
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    var words: String? {
        didSet {
            guard words != oldValue else { return }
            label.text = words
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        me.text = "Me"
        me.textAlignment = .center
        me.textColor = ChatPalette.label2
        me.backgroundColor = ChatPalette.fill3
        me.clipsToBounds = true
        addSubview(me)
        faceRing.isHidden = true
        faceRing.clipsToBounds = true
        addSubview(faceRing)
        label.textColor = ChatPalette.label2
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        updateFont()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: ChatCrumbWho, _) in view.updateFont() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func updateFont() {
        let ratio = HQFont.dynamicRatio(traitCollection)
        me.font = HQFont.system(ofSize: 8 * ratio, weight: .semibold)
        label.font = HQFont.system(ofSize: 12 * ratio, weight: .regular)
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    private var facesWidth: CGFloat { Self.side + (face == nil ? 0 : Self.side + Self.ring - Self.lap) }

    override var intrinsicContentSize: CGSize {
        CGSize(width: facesWidth + dp(7) + ceil(label.intrinsicContentSize.width), height: Self.side + Self.ring * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = Self.side, ring = Self.ring
        let top = (bounds.height - side) / 2
        me.frame = CGRect(x: 0, y: top, width: side, height: side)
        me.layer.cornerRadius = side / 2
        // The bot's face laps your disc, a ring of the page's colour between them.
        faceRing.frame = CGRect(x: side - Self.lap, y: top - ring, width: side + ring * 2, height: side + ring * 2)
        faceRing.layer.cornerRadius = faceRing.bounds.height / 2
        faceRing.backgroundColor = Theme.isDesktop ? HQPalette.barSurface : ChatPalette.page
        face?.frame = faceRing.bounds.insetBy(dx: ring, dy: ring)
        let x = facesWidth + dp(7)
        label.frame = CGRect(x: x, y: 0, width: max(0, bounds.width - x), height: bounds.height)
    }
}
