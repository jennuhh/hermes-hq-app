// [photoheads] The one place every face asks "does this bot wear a photo?" (docs/spec/3x-photoheads.md §4.5, §4.6).
// `BotPhotoStore` knows the verdicts and keeps the small picture files; this keeps the decoded pictures in memory and
// tells the faces on screen when one arrives, changes or goes. A face that gets nil draws the bot's head.
//
// [all-gateways] Holds one primary `BotPhotoStore` (the active gateway) plus optional secondary stores keyed by
// `accountId`, so bots with identical profile names (such as "default") on different gateways render their own
// photos simultaneously without ever bleeding across accounts.
//
// Faces reach it through the two entry points that take a profile: `HeadView.configure(raw:profile:accountId:working:)`
// and `HeadImage(raw:profile:accountId:size:working:)`. Anything new that draws a bot's picture must use one of those,
// or `faceImage` for a picture handed to the system (a notification, the reply peek, the Share sheet's roster).

import Observation
import UIKit

@MainActor @Observable
final class BotFaces {
    static let shared = BotFaces()
    /// The app-icon corner: a share of the picture's width, never a circle (owner, 2026-10-02).
    static let cornerShare: CGFloat = 0.2237
    /// Photos decoded before the first frame after a store is set (the top of the Bots list), within `firstPaintBudget`.
    static let firstPaintCount = 2
    static let firstPaintBudget: Duration = .milliseconds(4)
    private static let decodeSlots = AsyncLimiter(limit: 3)
    private static let photoBudget = 24 << 20
    @ObservationIgnored private var warmed = 0
    @ObservationIgnored private var resetWarmCount = false

    /// Bumped when any face may have changed. A SwiftUI face reads it so it is drawn again.
    private(set) var version = 0

    private final class Decoded {
        let image: UIImage
        let fingerprint: String
        var used = ContinuousClock.now
        var cost: Int { image.cgImage.map { $0.bytesPerRow * $0.height } ?? 256 * 256 * 4 }
        init(image: UIImage, fingerprint: String) { self.image = image; self.fingerprint = fingerprint }
    }

    @ObservationIgnored private var store: BotPhotoStore?
    /// [all-gateways] Secondary gateways' photo stores kept alongside the primary store, keyed by `account.id`.
    @ObservationIgnored private var secondaryStores: [String: BotPhotoStore] = [:]
    /// The decoded pictures, kept until a memory warning (`dropDecoded`). Keyed by `(accountId, profile)` so two
    /// gateways that each have a "default" bot never collide. A picture is a 256 px tile (~0.25 MB decoded), one per bot.
    @ObservationIgnored private var cache: [ScopedBotKey: Decoded] = [:]
    /// `(accountId, profile)` → the fingerprint being decoded.
    @ObservationIgnored private var decoding: [ScopedBotKey: String] = [:]
    @ObservationIgnored private let views = NSHashTable<HeadView>.weakObjects()
    /// Per-account monotonic epoch: bumped when that account's store is replaced or cleared so stale decodes drop.
    @ObservationIgnored private var storeEpochs: [String: Int] = [:]
    @ObservationIgnored private var memoryToken: NSObjectProtocol?

    /// The app uses `shared`; a test makes its own so it never sees another test's store.
    init() {
        memoryToken = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dropDecoded() }
        }
    }

    isolated deinit {
        if let memoryToken { NotificationCenter.default.removeObserver(memoryToken) }
    }

    /// The primary gateway's account id (the default target when a caller omits `accountId`).
    var primaryAccountId: String? { store?.account.id }

    // MARK: - Stores

    /// The signed-in primary account's pictures (sign-in, gateway switch), or nil (sign-out). Nothing of an
    /// unregistered account before is ever drawn after this, even for a bot of the same name.
    /// If `next` was already registered as a secondary store (fast promotion), its decoded pictures are preserved.
    func use(_ next: BotPhotoStore?) {
        if let prev = store, prev !== next {
            let prevId = prev.account.id
            // Keep `prev` intact only if it is explicitly registered as a secondary store.
            if secondaryStores[prevId] !== prev {
                detach(prev)
            }
        }
        guard let next else {
            warmed = 0 // A new sign-in has its own first-paint budget, even in the same turn.
            store = nil
            clearSecondaryStores(notifyViews: false)
            cache.removeAll()
            decoding.removeAll()
            version &+= 1
            for view in views.allObjects { view.syncPhoto() }
            return
        }

        let nextId = next.account.id
        let promoted: Bool
        if secondaryStores[nextId] === next {
            secondaryStores.removeValue(forKey: nextId)
            promoted = true
        } else {
            if let oldSecondary = secondaryStores.removeValue(forKey: nextId) {
                detach(oldSecondary)
            }
            promoted = false
        }

        store = next
        if !promoted {
            purgeAccount(nextId)
        }
        attach(next)
        decodeFirstPaint(next)
        version &+= 1
        for view in views.allObjects { view.syncPhoto() }
    }

    /// [all-gateways] Registers a secondary gateway's photo store alongside the primary store.
    func registerSecondary(_ secondary: BotPhotoStore) {
        let accountId = secondary.account.id
        if store === secondary { return }
        if let existing = secondaryStores[accountId] {
            if existing === secondary { return }
            detach(existing)
        }
        secondaryStores[accountId] = secondary
        purgeAccount(accountId)
        attach(secondary)
        decodeFirstPaint(secondary)
        version &+= 1
        syncViews(accountId: accountId)
    }

    /// [all-gateways] Removes a secondary gateway's photo store and clears its cached images.
    func unregisterSecondary(accountId: String) {
        guard let removed = secondaryStores.removeValue(forKey: accountId) else { return }
        guard store !== removed else { return }
        detach(removed)
        version &+= 1
        syncViews(accountId: accountId)
    }

    /// [all-gateways] Drops every secondary gateway's photo store (e.g., when All Gateways mode turns off).
    func clearSecondaryStores() {
        clearSecondaryStores(notifyViews: true)
    }

    private func clearSecondaryStores(notifyViews: Bool) {
        guard !secondaryStores.isEmpty else { return }
        let removedIds = Array(secondaryStores.keys)
        for accountId in removedIds {
            if let removed = secondaryStores.removeValue(forKey: accountId), store !== removed {
                detach(removed)
            }
        }
        guard notifyViews else { return }
        version &+= 1
        for accountId in removedIds { syncViews(accountId: accountId) }
    }

    private func attach(_ target: BotPhotoStore) {
        let accountId = target.account.id
        target.onChange = { [weak self, weak target] profile in
            guard let self, let target, self.isRegistered(target) else { return }
            self.changed(profile, in: target, accountId: accountId)
        }
        // The gateway turned out to store pictures (or not to): a page that asked before the first roster answer
        // (Edit Bot's Picture section) is drawn again.
        target.onSupportChange = { [weak self, weak target] in
            guard let self, let target, self.isRegistered(target) else { return }
            self.version &+= 1
        }
    }

    private func detach(_ target: BotPhotoStore) {
        target.onChange = nil
        target.onSupportChange = nil
        purgeAccount(target.account.id)
    }

    private func purgeAccount(_ accountId: String) {
        storeEpochs[accountId, default: 0] &+= 1
        cache = cache.filter { $0.key.accountId != accountId }
        decoding = decoding.filter { $0.key.accountId != accountId }
    }

    private func isRegistered(_ candidate: BotPhotoStore) -> Bool {
        store === candidate || secondaryStores[candidate.account.id] === candidate
    }

    private func resolvedStore(accountId: String?) -> BotPhotoStore? {
        guard let accountId, !accountId.isEmpty else { return store }
        if store?.account.id == accountId { return store }
        return secondaryStores[accountId]
    }

    private func syncViews(accountId: String) {
        let isPrimary = store?.account.id == accountId
        for view in views.allObjects {
            if view.faceAccountId == accountId || (isPrimary && view.faceAccountId == nil) {
                view.syncPhoto()
            }
        }
    }

    /// Bot Info opened for this bot: look at the gateway's picture again unless it was checked in the last minute.
    func refresh(_ profile: String, accountId: String? = nil) { resolvedStore(accountId: accountId)?.refresh(profile) }

    /// The Bots list was pulled: the same for every bot that has a picture.
    func refreshAll(accountId: String? = nil) { resolvedStore(accountId: accountId)?.refreshAll() }

    /// Whether the signed-in gateway (or specified account) can store bot pictures at all (an older one has no asset store: DECISION D6).
    /// Reads `version`, so whoever observes this is told when the first roster answer settles it.
    var supportsPictures: Bool {
        supportsPictures(accountId: nil)
    }

    func supportsPictures(accountId: String?) -> Bool {
        _ = version
        return resolvedStore(accountId: accountId)?.supportsAssets ?? false
    }

    /// Whether `store` is the primary one faces draw from (tests).
    func isUsing(_ candidate: BotPhotoStore) -> Bool { store === candidate }

    /// Whether a photo store is currently registered (primary or secondary) for `accountId`.
    func hasStore(for accountId: String) -> Bool { resolvedStore(accountId: accountId) != nil }

    /// The top of the list, decoded on the spot so the first frame shows photos rather than heads that then change.
    private func decodeFirstPaint(_ target: BotPhotoStore) {
        // One small first-frame budget shared by gateways registered on the same turn.
        if !resetWarmCount {
            resetWarmCount = true
            DispatchQueue.main.async { [weak self] in
                self?.warmed = 0
                self?.resetWarmCount = false
            }
        }
        let began = ContinuousClock.now
        let accountId = target.account.id
        for profile in target.order.prefix(Self.firstPaintCount) {
            guard let fingerprint = target.fingerprint(for: profile), let url = target.photoURL(for: profile) else { continue }
            let key = ScopedBotKey(accountId: accountId, profile: profile)
            if cache[key]?.fingerprint == fingerprint { continue }
            guard warmed < Self.firstPaintCount else { break }
            warmed += 1
            guard let data = try? Data(contentsOf: url), let image = Self.decode(data) else { continue }
            remember(image, key: key, fingerprint: fingerprint)
            if ContinuousClock.now - began >= Self.firstPaintBudget { break }
        }
    }

    // MARK: - Faces

    /// The bot's photo, ready to draw; nil when the head wins or the picture is not decoded yet (the face is told when
    /// it is). Pass `accountId` when drawing bots across multiple gateways simultaneously.
    func photo(for profile: String, accountId: String? = nil) -> UIImage? {
        guard let target = resolvedStore(accountId: accountId),
              let fingerprint = target.fingerprint(for: profile) else { return nil }
        let key = ScopedBotKey(accountId: target.account.id, profile: profile)
        let held = cache[key]
        held?.used = .now
        if let held, held.fingerprint == fingerprint { return held.image }
        decode(profile, fingerprint: fingerprint, from: target)
        // A photo replaced by another keeps the old picture for the moment the new one takes to decode.
        return held?.image
    }

    /// Whether a face for this bot draws a photo (decoded or about to be).
    func showsPhoto(_ profile: String, accountId: String? = nil) -> Bool {
        resolvedStore(accountId: accountId)?.hasPhoto(profile) ?? false
    }

    /// [ship, m9: share + photoheads] The photo a bot wears, for the Share sheet's roster: its kept file and the
    /// picture's fingerprint (the same one `faceKey` names). nil for a bot that wears its head.
    func sharePhoto(_ profile: String, accountId: String? = nil) -> SharePhoto? {
        guard let target = resolvedStore(accountId: accountId),
              let fingerprint = target.fingerprint(for: profile),
              let url = target.photoURL(for: profile) else { return nil }
        return SharePhoto(fingerprint: fingerprint, url: url)
    }

    /// A `HeadView` that shows a profile's face: told when that face changes. Held weakly.
    func register(_ view: HeadView) { views.add(view) }

    private func changed(_ profile: String, in target: BotPhotoStore, accountId: String) {
        let key = ScopedBotKey(accountId: accountId, profile: profile)
        if !target.hasPhoto(profile) {
            cache[key] = nil
            decoding[key] = nil
        } else if let fingerprint = target.fingerprint(for: profile), cache[key]?.fingerprint != fingerprint {
            // Decode first; the faces are told when the picture is ready (no head in between two photos, and nobody
            // is told about a photo that cannot be drawn yet). A file that turns out damaged comes back here through
            // `discardUnreadable` with no photo, and is told then.
            decode(profile, fingerprint: fingerprint, from: target)
            return
        }
        notify(profile, accountId: accountId)
    }

    private func notify(_ profile: String, accountId: String) {
        version &+= 1
        let isPrimary = store?.account.id == accountId
        for view in views.allObjects where view.faceProfile == profile {
            if view.faceAccountId == accountId || (isPrimary && view.faceAccountId == nil) {
                view.syncPhoto()
            }
        }
        if isPrimary { noteFacesChanged() }
    }

    /// Told a moment after any primary bot's face changed (several changes at once tell it once): whoever hands faces to
    /// the system (the pictures kept for pushed alerts) draws them again.
    @ObservationIgnored var onFacesChanged: (() -> Void)?
    @ObservationIgnored private var changeNotice: Task<Void, Never>?

    private func noteFacesChanged() {
        guard onFacesChanged != nil, changeNotice == nil else { return }
        changeNotice = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            self.changeNotice = nil
            self.onFacesChanged?()
        }
    }

    private func decode(_ profile: String, fingerprint: String, from target: BotPhotoStore) {
        let accountId = target.account.id
        let key = ScopedBotKey(accountId: accountId, profile: profile)
        guard decoding[key] != fingerprint else { return }
        decoding[key] = fingerprint
        let epoch = storeEpochs[accountId, default: 0]
        Task { [weak self, weak target] in
            let slots = Self.decodeSlots
            do { try await slots.acquire() } catch { return }
            defer { Task { await slots.release() } }
            guard self?.decoding[key] == fingerprint, self?.storeEpochs[accountId, default: 0] == epoch else { return }
            let data = await target?.photoData(for: profile)
            let image = await Self.decodeOffMain(data)
            guard let self, let target, self.storeEpochs[accountId, default: 0] == epoch,
                  self.isRegistered(target) else { return }
            guard self.decoding[key] == fingerprint else { return }       // a newer picture is being decoded
            self.decoding[key] = nil
            guard target.fingerprint(for: profile) == fingerprint else { return }
            guard let image else {
                // The kept file is damaged: forget it (the head shows) and let the store fetch the picture again.
                target.discardUnreadable(profile)
                return
            }
            self.remember(image, key: key, fingerprint: fingerprint)
            self.notify(profile, accountId: accountId)
        }
    }

    private func remember(_ image: UIImage, key: ScopedBotKey, fingerprint: String) {
        cache[key] = Decoded(image: image, fingerprint: fingerprint)
        var total = cache.values.reduce(0) { $0 + $1.cost }
        while total > Self.photoBudget, let oldest = cache.min(by: { $0.value.used < $1.value.used }) {
            total -= oldest.value.cost
            cache.removeValue(forKey: oldest.key)
        }
    }

    /// A memory warning: the decoded pictures go. Faces on screen keep what they hold; the next ask decodes again.
    /// A decode still running is left to finish and tell its faces: forgetting it here dropped its picture when it
    /// came back, and the faces that had asked kept the generated head until something else drew them again.
    func dropDecoded() {
        cache.removeAll()
    }

    private nonisolated static func decode(_ data: Data) -> UIImage? {
        guard let image = UIImage(data: data), image.size.width >= 1, image.size.height >= 1 else { return nil }
        return image.preparingForDisplay() ?? image
    }

    private nonisolated static func decodeOffMain(_ data: Data?) async -> UIImage? {
        guard let data else { return nil }
        return await Task.detached(priority: .userInitiated) { decode(data) }.value
    }

    // MARK: - Faces handed out as pictures (§4.6)

    enum FaceShape { case appIcon, square }

    /// What names a bot's face: changes when its photo or its head does, and is the same on every launch (whoever
    /// keeps faces between launches, like the Share sheet's roster, compares it with the one it stored).
    func faceKey(profile: String, raw: JSONValue?, accountId: String? = nil) -> String {
        if let fingerprint = resolvedStore(accountId: accountId)?.fingerprint(for: profile) { return "photo:" + fingerprint }
        return Self.headKey(raw)
    }

    /// "head:" and a digest of the head record written with its keys in order; "head:none:shape" for a bot with no
    /// record (it wears its Shapes default; the ":shape" retires the dot-matrix faces saved under "head:none").
    nonisolated static func headKey(_ raw: JSONValue?) -> String {
        guard let raw, raw != .null else { return "head:none:shape" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(raw) else { return "head:none:shape" }
        return "head:" + BotPicture.fingerprint(data)
    }

    /// A bot's face as a picture, and whether that picture is its photo.
    struct Face {
        let image: UIImage
        let isPhoto: Bool
    }

    /// The bot's face as a picture `side` points wide: its photo (aspect-filled; `appIcon` rounds the corners, `square`
    /// leaves them for whoever draws it), or its head as the head draws itself. A bot whose photo cannot be drawn yet
    /// gets its head; `readyFace` says so instead.
    func faceImage(profile: String, raw: JSONValue?, side: CGFloat, scale: CGFloat, dark: Bool, shape: FaceShape,
                   accountId: String? = nil) -> UIImage {
        readyFace(profile: profile, raw: raw, side: side, scale: scale, dark: dark, shape: shape, accountId: accountId)?.image
            ?? headImage(profile: profile, raw: raw, side: side, scale: scale, dark: dark)
    }

    /// The same, saying which it is. nil when the bot wears a photo that is not in memory and not on this phone's disk
    /// yet (it was just fetched and its file is still being written): the caller draws the head as a head, or waits
    /// for `onFacesChanged`, rather than keeping a head under the photo's name.
    func readyFace(profile: String, raw: JSONValue?, side: CGFloat, scale: CGFloat, dark: Bool, shape: FaceShape,
                   accountId: String? = nil) -> Face? {
        guard showsPhoto(profile, accountId: accountId) else {
            return Face(image: headImage(profile: profile, raw: raw, side: side, scale: scale, dark: dark), isPhoto: false)
        }
        guard let photo = readyPhoto(profile, accountId: accountId) else { return nil }
        return Face(image: Self.tile(photo, side: side, scale: scale, shape: shape), isPhoto: true)
    }

    func headImage(profile: String, raw: JSONValue?, side: CGFloat, scale: CGFloat, dark: Bool) -> UIImage {
        HeadImageCache.shared.image(for: Head.resolve(raw, profile: profile), side: side, scale: scale, dark: dark)
    }

    /// The bot's photo if it is decoded and in memory. Nothing is read or decoded.
    func cachedPhoto(_ profile: String, accountId: String? = nil) -> UIImage? {
        guard let target = resolvedStore(accountId: accountId),
              let fingerprint = target.fingerprint(for: profile) else { return nil }
        let key = ScopedBotKey(accountId: target.account.id, profile: profile)
        guard let held = cache[key], held.fingerprint == fingerprint else { return nil }
        return held.image
    }

    /// The photo now, decoding it on the spot when it is not in memory. Only for one face that cannot wait (the reply
    /// peek); anything that walks the whole roster uses `cachedPhoto` and `photoCopy`.
    private func readyPhoto(_ profile: String, accountId: String? = nil) -> UIImage? {
        guard let target = resolvedStore(accountId: accountId),
              let fingerprint = target.fingerprint(for: profile) else { return nil }
        let key = ScopedBotKey(accountId: target.account.id, profile: profile)
        if let held = cache[key], held.fingerprint == fingerprint { return held.image }
        guard let url = target.photoURL(for: profile), let data = try? Data(contentsOf: url), let image = Self.decode(data) else { return nil }
        remember(image, key: key, fingerprint: fingerprint)
        return image
    }

    /// The bot's photo for a copy kept outside the app's own faces (the picture saved for pushed alerts): read after
    /// any write of its file still on its way and decoded off the main actor, and not kept in memory here (a roster of
    /// 200 photos would push the faces on screen out). nil for a head, a file that cannot be read, or a store that
    /// changed meanwhile. `fingerprint` is the picture's, as in `faceKey`.
    func photoCopy(for profile: String, accountId: String? = nil) async -> (image: UIImage, fingerprint: String)? {
        guard let target = resolvedStore(accountId: accountId),
              let fingerprint = target.fingerprint(for: profile) else { return nil }
        let targetId = target.account.id
        let key = ScopedBotKey(accountId: targetId, profile: profile)
        if let held = cache[key], held.fingerprint == fingerprint { return (held.image, fingerprint) }
        let epoch = storeEpochs[targetId, default: 0]
        let data = await target.photoData(for: profile)
        let image = await Self.decodeOffMain(data)
        guard self.storeEpochs[targetId, default: 0] == epoch,
              self.isRegistered(target),
              target.fingerprint(for: profile) == fingerprint else { return nil }
        guard let image else {
            // The kept file is missing or damaged: forget it (the head shows) and let the store fetch the picture again.
            target.discardUnreadable(profile)
            return nil
        }
        return (image, fingerprint)
    }

    static func tile(_ photo: UIImage, side: CGFloat, scale: CGFloat, shape: FaceShape) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, scale)
        format.opaque = false
        format.preferredRange = .standard
        let box = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: box.size, format: format).image { _ in
            if shape == .appIcon {
                UIBezierPath(roundedRect: box, cornerRadius: side * cornerShare).addClip()
            }
            photo.draw(in: fillRect(photo.size, in: box))
        }
    }

    /// Aspect fill, centred (`object-fit: cover`).
    static func fillRect(_ size: CGSize, in box: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return box }
        let k = max(box.width / size.width, box.height / size.height)
        let width = size.width * k, height = size.height * k
        return CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height)
    }
}
