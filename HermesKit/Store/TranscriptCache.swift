// Durable chat-tail cache (spec 03 §7.2, native M1 sizing §7.2.1).
//
// Key: (account id, profile, stored session id). Location:
//   Application Support/transcripts/<accountKey>/<profile>/<storedId>.hqt   (accountKey = SHA-256 prefix of the account id)
// Entry: newest 40 messages, tool details reduced to short heads; ≤256 KiB encoded, else 40 without tool details, then
// the web's ladder 8 → 3 → 1 → a `partial` display copy (used only for the offline cold-launch restore). 64 entries /
// 16 MiB on disk, LRU by last read or write, the chat on screen is never evicted. ≤8 decoded entries kept in memory.
// On push only memory is synchronous. Disk misses join a per-chat read on the writer queue. `save` updates memory
// at once and writes 100 ms later, coalesced per chat, atomically, off the main thread.

import CryptoKit
import Foundation
import Synchronization

nonisolated final class TranscriptCache: Sendable {
    nonisolated struct Key: Hashable, Sendable {
        var account: String
        var profile: String
        var storedId: String
    }

    nonisolated struct Limits: Sendable {
        var messagesPerEntry = 40
        var entryBytes = 256 * 1024
        var maxEntries = 64
        var totalBytes = 16 * 1024 * 1024
        #if targetEnvironment(macCatalyst)
        var memoryEntries = 32
        #else
        var memoryEntries = 8
        #endif
        var writeDelay: Duration = .milliseconds(100)
    }

    static let shared = TranscriptCache()

    let root: URL
    let limits: Limits

    nonisolated private struct IndexEntry: Codable, Sendable { var bytes: Int; var used: Double; var saved: Double }
    nonisolated private struct State: Sendable {
        var memory: [Key: TranscriptEntry] = [:]
        var memoryOrder: [Key] = []              // most recent last
        var index: [String: IndexEntry] = [:]     // by relative path
        var indexLoaded = false
        var indexDirty = false
        var indexFlushScheduled = false
        var rootExcludedFromBackup = false
        var pending: [Key: (entry: TranscriptEntry, generation: Int)] = [:]
        var generation = 0
        var visible: Set<Key> = []
        var purgeGeneration = 0
        var invalidation = 0
        var reads: [Key: ReadFlight] = [:]
        /// [load-cache] Chats deleted this run (`account` + "\n" + stored id): a later save of one is dropped, so the
        /// chat deleted from its own screen doesn't write its tail back as it closes.
        var deleted: Set<String> = []
        /// [13-7] Accounts purged this run (signed out, or the gateway removed): a chat still open as the screen
        /// changes saves its tail as it closes, and that save is dropped until the account is signed in again.
        var purged: Set<String> = []
    }

    private let state = Mutex(State())
    private let io = DispatchQueue(label: "hq.transcript-cache", qos: .utility)

    init(root: URL? = nil, limits: Limits = Limits()) {
        if let root {
            self.root = root
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.root = base.appending(path: "transcripts", directoryHint: .isDirectory)
        }
        self.limits = limits
    }

    // MARK: Keys and paths

    static func accountKey(_ accountId: String) -> String {
        let digest = SHA256.hash(data: Data(accountId.utf8))
        return digest.prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private static func safeComponent(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? "default" : trimmed
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
        return encoded == "." || encoded == ".." ? "%2E" + encoded : encoded
    }

    static func key(account: String, profile: String, storedId: String) -> Key {
        let p = profile.trimmingCharacters(in: .whitespacesAndNewlines)
        return Key(account: account, profile: p.isEmpty ? "default" : p, storedId: storedId)
    }

    private func relativePath(_ key: Key) -> String {
        "\(Self.accountKey(key.account))/\(Self.safeComponent(key.profile))/\(Self.safeComponent(key.storedId)).hqt"
    }

    private func fileURL(_ relative: String) -> URL { root.appending(path: relative, directoryHint: .notDirectory) }
    private var indexURL: URL { root.appending(path: "index.json", directoryHint: .notDirectory) }

    // MARK: Reads (screen opens use memoryEntry + warm; loadEntry is synchronous)

    /// The cached tail for a chat, nil when there is none (partial offline copies are not returned here).
    func load(account: String, profile: String, storedId: String) -> [ChatMessage]? {
        loadEntry(account: account, profile: profile, storedId: storedId)?.messages
    }

    nonisolated private struct ReadFlight: Sendable {
        let id = UUID()
        var callbacks: [@MainActor @Sendable () -> Void] = []
    }

    /// Never touches disk. A shortened copy is still a hit for the purposes of avoiding a second decode.
    func memoryEntry(_ key: Key, allowPartial: Bool = false) -> TranscriptEntry? {
        let rel = relativePath(key)
        return state.withLock { s in
            guard let entry = s.pending[key]?.entry ?? s.memory[key] else { return nil }
            touchMemory(&s, key, entry)
            if s.index[rel] != nil { s.index[rel]?.used = Date().timeIntervalSince1970; s.indexDirty = true }
            return entry.partial && !allowPartial ? nil : entry
        }
    }

    /// All opens of this key join one read on the writer queue. Callbacks re-peek memory on main,
    /// so a purge or replacement after decode but before delivery cannot resurrect the old entry.
    func warm(_ key: Key, completion: @escaping @MainActor @Sendable () -> Void) {
        let flight = state.withLock { s -> UUID? in
            guard !s.purged.contains(key.account), !s.deleted.contains(Self.deletedKey(key.account, key.storedId)) else { return nil }
            let start = s.reads[key] == nil
            s.reads[key, default: ReadFlight()].callbacks.append(completion)
            return start ? s.reads[key]?.id : nil
        }
        guard let flight else { return }
        io.async { [self] in
            guard state.withLock({ $0.reads[key]?.id == flight }) else { return }
            if memoryEntry(key, allowPartial: true) == nil { _ = readDisk(key, flight: flight) }
            let callbacks = state.withLock { s -> [@MainActor @Sendable () -> Void] in
                guard s.reads[key]?.id == flight else { return [] }
                return s.reads.removeValue(forKey: key)?.callbacks ?? []
            }
            DispatchQueue.main.async { callbacks.forEach { $0() } }
        }
    }

    func loadEntry(account: String, profile: String, storedId: String, allowPartial: Bool = false,
                   memoryOnly: Bool = false) -> TranscriptEntry? {
        let key = Self.key(account: account, profile: profile, storedId: storedId)
        guard let entry = memoryEntry(key, allowPartial: true) ?? (memoryOnly ? nil : readDisk(key)) else { return nil }
        return entry.partial && !allowPartial ? nil : entry
    }

    private func readDisk(_ key: Key, flight: UUID? = nil) -> TranscriptEntry? {
        let rel = relativePath(key)
        let now = Date().timeIntervalSince1970
        let before = state.withLock { $0.invalidation }
        let url = fileURL(rel)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        guard let entry = try? TranscriptEntry.decode(data) else {
            // Corrupt or truncated: drop it so every later open doesn't pay (or trip over) it again.
            // [diagnostics] §7: the chat opens without its saved copy; say so once (sizes only, never content).
            ScreenFault.report(screen: "chat", message: "saved chat could not be read (\(data.count) bytes)", path: ["TranscriptCache"])
            state.withLock { s in s.index[rel] = nil; if s.indexLoaded { s.indexDirty = true } }
            io.async { [self] in
                // Re-check on the writer queue: a save may have replaced the file meanwhile.
                guard let again = try? Data(contentsOf: url), (try? TranscriptEntry.decode(again)) == nil else { return }
                loadIndexIfNeeded()
                state.withLock { s in s.index[rel] = nil; s.indexDirty = true }
                try? FileManager.default.removeItem(at: url)
                saveIndexIfNeeded(force: true)
            }
            return nil
        }
        return state.withLock { s -> TranscriptEntry? in
            guard !s.purged.contains(key.account), !s.deleted.contains(Self.deletedKey(key.account, key.storedId)),
                  flight != nil || before == s.invalidation else { return nil }
            if let flight, s.reads[key]?.id != flight { return nil }
            if let newer = s.pending[key]?.entry ?? s.memory[key] { return newer }
            touchMemory(&s, key, entry)
            if s.index[rel] != nil { s.index[rel]?.used = now; s.indexDirty = true }
            return entry
        }
    }

    /// When the chat's tail was saved (staleness, spec 03 §4.1: `savedAt + 1 s < last_active`).
    func savedAt(account: String, profile: String, storedId: String) -> Date? {
        loadEntry(account: account, profile: profile, storedId: storedId, allowPartial: true)?.savedAt
    }

    /// In-memory-only `savedAt` lookup (zero disk `open()`): returns `.some(date)` if known in pending/memory/loaded
    /// index, `.some(nil)` if the index is loaded and definitely has no entry, or `nil` if disk must be consulted (#349).
    func cachedSavedAt(account: String, profile: String, storedId: String) -> Date?? {
        let key = Self.key(account: account, profile: profile, storedId: storedId)
        let rel = relativePath(key)
        return state.withLock { s in
            if let hit = s.pending[key]?.entry.savedAt ?? s.memory[key]?.savedAt { return .some(hit) }
            guard s.indexLoaded else { return nil }
            if let entry = s.index[rel] { return .some(Date(timeIntervalSince1970: entry.saved)) }
            return .some(nil)
        }
    }

    /// [perf] `savedAt` without the decode: the warmer asks this of ~30 chats per check, and through `loadEntry` each
    /// miss read and decoded a whole tail on main and pushed it into the 8-entry memory LRU, evicting the tails the owner
    /// actually opens. This reads the pending, in-memory, or loaded-index copy, else the file's 13-byte header, and
    /// touches no LRU.
    func savedAtPeek(account: String, profile: String, storedId: String) -> Date? {
        if let known = cachedSavedAt(account: account, profile: profile, storedId: storedId) { return known }
        let key = Self.key(account: account, profile: profile, storedId: storedId)
        guard let handle = try? FileHandle(forReadingFrom: fileURL(relativePath(key))) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 13), head.count == 13 else { return nil }
        return TranscriptEntry.peekSavedAt(head)
    }

    private func touchMemory(_ s: inout State, _ key: Key, _ entry: TranscriptEntry) {
        s.memory[key] = entry
        s.memoryOrder.removeAll { $0 == key }
        s.memoryOrder.append(key)
        while s.memoryOrder.count > limits.memoryEntries {
            let old = s.memoryOrder.removeFirst()
            if !s.visible.contains(old) { s.memory[old] = nil } else { s.memoryOrder.append(old); break }
        }
    }

    // MARK: Writes

    /// Saves the newest messages of a chat. Pending/streaming messages are skipped (backend truth only); tool details are
    /// reduced to their cache copy (`ToolDetail.slimmedForCache`, the inline diff only for the newest turn).
    func save(_ messages: [ChatMessage], meta: [String: MessageMeta], account: String, profile: String, storedId: String,
              savedAt: Date = Date()) {
        let key = Self.key(account: account, profile: profile, storedId: storedId)
        var tail: [ChatMessage] = []
        for message in messages.reversed() where !message.isPending && !message.isStreaming {
            guard tail.count < limits.messagesPerEntry else { break }
            var copy = message
            copy.revision = 0
            tail.append(copy)
        }
        tail.reverse()
        let newestAssistant = tail.last { $0.role == .assistant }?.id
        var tailMeta: [String: MessageMeta] = [:]
        for m in tail {
            guard var mm = meta[m.id] else { continue }
            if !mm.tools.isEmpty {
                let keepDiff = m.id == newestAssistant
                mm.tools = mm.tools.mapValues { $0.isCacheCopy ? $0 : $0.slimmedForCache(keepDiff: keepDiff) }
            }
            tailMeta[m.id] = mm
        }
        let entry = TranscriptEntry(messages: tail, meta: tailMeta, savedAt: savedAt)
        // A settle and its immediately following synchronization commonly describe exactly the same tail.
        // Compare outside the lock and keep the pending write's order/deadline.
        if let previous = state.withLock({ $0.pending[key] }),
           abs(previous.entry.savedAt.timeIntervalSince(savedAt)) < 0.1,
           previous.entry.messages == tail, previous.entry.meta == tailMeta,
           state.withLock({ $0.pending[key]?.generation == previous.generation }) { return }
        guard let generation = state.withLock({ s -> Int? in
            guard !s.deleted.contains(Self.deletedKey(account, storedId)), !s.purged.contains(account) else { return nil }
            s.generation += 1
            s.pending[key] = (entry, s.generation)
            touchMemory(&s, key, entry)
            return s.generation
        }) else { return }
        let delay = limits.writeDelay
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        io.asyncAfter(deadline: .now() + seconds) { [self] in
            write(key, generation: generation)
        }
    }

    /// Writes everything pending now and waits (app backgrounding, tests).
    func flush() {
        io.sync {
            let keys = state.withLock { Array($0.pending.keys) }
            for key in keys { write(key, generation: nil) }
            saveIndexIfNeeded(force: false)
        }
    }

    /// The chat on screen is never evicted (pass nil when it closes).
    func setVisible(_ key: Key?, visible: Bool = true) {
        guard let key else { return }
        state.withLock { s in if visible { s.visible.insert(key) } else { s.visible.remove(key) } }
    }

    private func write(_ key: Key, generation: Int?) {
        guard let job = state.withLock({ s -> (TranscriptEntry, Int)? in
            guard let p = s.pending[key], generation == nil || p.generation == generation else { return nil }
            s.pending[key] = nil
            return (p.entry, s.purgeGeneration)
        }) else { return }
        let (entry, purgeGeneration) = job
        loadIndexIfNeeded()
        let rel = relativePath(key)
        let url = fileURL(rel)
        guard let data = admit(entry) else {
            AppLog.trace("store", "transcript cache: a newer tail wasn't admitted, kept the older one marked stale")
            markStale(url)
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            excludeRootFromBackup()
            guard state.withLock({ $0.purgeGeneration == purgeGeneration }) else { return }
            try data.write(to: url, options: [.atomic])
            let now = Date().timeIntervalSince1970
            state.withLock { s in
                s.index[rel] = IndexEntry(bytes: data.count, used: now, saved: entry.savedAt.timeIntervalSince1970)
                s.indexDirty = true
            }
        } catch {
            AppLog.swallowed("store", "write transcript cache tail", error)
            return
        }
        evictIfNeeded()
        scheduleIndexSave()
    }

    /// The size ladder (R:src/transcript-persistence.ts:221-262): 40 → 40 without tool details → 8 → 3 → 1 → partial
    /// copy; nil = can't admit. The native-only second rung keeps a tool-heavy chat's whole first screen.
    func admit(_ entry: TranscriptEntry) -> Data? {
        let full = entry.encoded()
        if full.count <= limits.entryBytes { return full }
        let stripped = Self.withoutToolDetails(entry)
        if stripped != entry {
            let data = stripped.encoded()
            if data.count <= limits.entryBytes { return data }
        }
        for count in [8, 3, 1] where count < entry.messages.count {
            var smaller = entry
            smaller.messages = Array(entry.messages.suffix(count))
            smaller.meta = entry.meta.filter { id, _ in smaller.messages.contains { $0.id == id } }
            let data = smaller.encoded()
            if data.count <= limits.entryBytes { return data }
        }
        var cap = 8000
        while cap >= 250 {
            let data = Self.partialCopy(entry, textCap: cap).encoded()
            if data.count <= limits.entryBytes { return data }
            cap /= 2
        }
        return nil
    }

    /// Same messages; step-sheet details dropped and tool args cut to 512 bytes (the rows still draw).
    static func withoutToolDetails(_ entry: TranscriptEntry) -> TranscriptEntry {
        var out = entry
        out.messages = entry.messages.map { m in
            guard m.parts.contains(where: TranscriptMerge.isTool) else { return m }
            var c = m
            c.parts = m.parts.map { part in
                // [drafts] A draft call keeps its words: its card is drawn from them (cut, it would draw as a plain step).
                // [shopping] [travel] So do product, order, flight and hotel cards. [asks] And ask cards. [proactive-deck] And a task deck's
                // call (its cards are on `call.card`, which no rung of the ladder cuts).
                guard case .tool(var call) = part, call.name != DraftCards.tool, !ShoppingCards.tools.contains(call.name),
                      !TravelCards.tools.contains(call.name), call.name != AskCards.tool,
                      !MessageAlertCards.tools.contains(call.name),
                      call.name != ProactiveDeckCards.tool else { return part }
                call.argsText = call.argsText.map { ChatText.clip($0, max: 512) }
                return .tool(call)
            }
            return c
        }
        out.meta = entry.meta.compactMapValues { mm in
            var c = mm
            c.tools = [:]
            return c.isDefault ? nil : c
        }
        return out
    }

    static let partialNote = "\n\n… _Shortened offline copy. Reconnect to load the rest._"

    /// Bounded display copy of the newest ≤3 messages (texts ≤ cap chars, tools without args/results, ≤24 parts).
    /// A call's card stays (`call.card`: at most 16 short lines, or a task deck's ≤4 admitted cards), so a
    /// [proactive-deck] deck still draws from this smallest copy with the plugin's own card ids, and what was started
    /// or hidden still applies to it. Its arguments go like any other call's: the deck is never drawn from them.
    static func partialCopy(_ entry: TranscriptEntry, textCap: Int) -> TranscriptEntry {
        func cut(_ t: String) -> String { t.count <= textCap ? t : String(t.prefix(textCap)) + partialNote }
        let messages = entry.messages.suffix(3).map { m -> ChatMessage in
            var c = m
            c.parts = m.parts.prefix(24).map { part in
                switch part {
                case .text(let t): return .text(cut(t))
                case .reasoning(let t): return .reasoning(cut(t))
                case .tool(var call):
                    call.argsText = nil
                    call.summary = "Output left out of the offline copy."
                    return .tool(call)
                }
            }
            return c
        }
        var meta: [String: MessageMeta] = [:]
        for m in messages { if var mm = entry.meta[m.id] { mm.tools = [:]; if !mm.isDefault { meta[m.id] = mm } } }
        return TranscriptEntry(messages: Array(messages), meta: meta, savedAt: entry.savedAt, partial: true)
    }

    /// A newer tail that can't be admitted never deletes the older one: keep it, marked stale.
    private func markStale(_ url: URL) {
        guard var data = try? Data(contentsOf: url), data.count > 12 else { return }
        data[data.startIndex + 12] |= 2
        try? data.write(to: url, options: [.atomic])
    }

    private func evictIfNeeded() {
        let victims: [String] = state.withLock { s in
            let visible = Set(s.visible.map { relativePath($0) })
            var total = s.index.values.reduce(0) { $0 + $1.bytes }
            var count = s.index.count
            var out: [String] = []
            for (rel, e) in s.index.sorted(by: { $0.value.used < $1.value.used }) {
                guard count > limits.maxEntries || total > limits.totalBytes else { break }
                if visible.contains(rel) { continue }
                out.append(rel); total -= e.bytes; count -= 1
            }
            for rel in out { s.index[rel] = nil }
            s.memory = s.memory.filter { key, _ in !out.contains(relativePath(key)) }
            s.memoryOrder.removeAll { out.contains(relativePath($0)) }
            return out
        }
        for rel in victims { try? FileManager.default.removeItem(at: fileURL(rel)) }
    }

    // MARK: Index

    private func loadIndexIfNeeded() {
        guard !state.withLock({ $0.indexLoaded }) else { return }
        var loaded: [String: IndexEntry] = [:]
        var rebuilt = false
        if let data = try? Data(contentsOf: indexURL), let decoded = try? JSONDecoder().decode([String: IndexEntry].self, from: data) {
            loaded = decoded
        } else if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
            // Rebuild from the files on disk (first run after an index loss).
            for case let url as URL in walker where url.pathExtension == "hqt" {
                guard let rel = Self.relativePath(of: url, under: root) else { continue }
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let t = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                loaded[rel] = IndexEntry(bytes: values?.fileSize ?? 0, used: t, saved: t)
            }
            rebuilt = !loaded.isEmpty
            AppLog.trace("store", "transcript cache: index missing, rebuilt \(loaded.count) entries from disk")
        }
        state.withLock { s in
            for (rel, e) in loaded where s.index[rel] == nil { s.index[rel] = e }
            s.indexLoaded = true
            if rebuilt { s.indexDirty = true }
        }
    }

    /// [13-16] A file's path under the cache's folder, with the links resolved on both sides: the walk may name it
    /// /private/var/… while the folder is /var/… (iOS), and a plain text cut then left entries that pointed nowhere,
    /// which eviction could never delete.
    nonisolated static func relativePath(of url: URL, under root: URL) -> String? {
        let base = root.resolvingSymlinksInPath().path + "/"
        let path = url.resolvingSymlinksInPath().path
        guard path.hasPrefix(base) else { return nil }
        return String(path.dropFirst(base.count))
    }

    /// [battery] Debounce index.json atomic writes by 1.5 s so chat-tail saves coalesce instead of rewriting the whole
    /// JSON index on every single tail write. `flush()`, `diskBytes`, `entryCount`, and invalidations flush immediately.
    private func scheduleIndexSave() {
        let shouldSchedule = state.withLock { s -> Bool in
            guard !s.indexFlushScheduled else { return false }
            s.indexFlushScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        io.asyncAfter(deadline: .now() + 1.5) { [self] in
            state.withLock { $0.indexFlushScheduled = false }
            saveIndexIfNeeded(force: false)
        }
    }

    private func saveIndexIfNeeded(force: Bool) {
        let snapshot: [String: IndexEntry]? = state.withLock { s in
            guard s.indexLoaded, force || s.indexDirty else { return nil }
            s.indexDirty = false
            return s.index
        }
        guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: indexURL, options: [.atomic])
        } catch {
            state.withLock { $0.indexDirty = true }
            AppLog.swallowed("store", "save transcript cache index", error)
        }
    }

    private func excludeRootFromBackup() {
        let needed = state.withLock { s -> Bool in
            guard !s.rootExcludedFromBackup else { return false }
            s.rootExcludedFromBackup = true
            return true
        }
        guard needed else { return }
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    // MARK: Invalidation (spec 03 §7.2)

    /// Failed resume / session not found: drop that scope's entry.
    func remove(account: String, profile: String, storedId: String) {
        let key = Self.key(account: account, profile: profile, storedId: storedId)
        let rel = relativePath(key)
        state.withLock { s in
            s.invalidation &+= 1
            s.reads[key] = nil
            s.pending[key] = nil; s.memory[key] = nil; s.memoryOrder.removeAll { $0 == key }; s.index[rel] = nil
        }
        io.async { [self] in
            loadIndexIfNeeded()
            state.withLock { s in s.index[rel] = nil; s.indexDirty = true }
            try? FileManager.default.removeItem(at: fileURL(rel))
            saveIndexIfNeeded(force: true)
        }
    }

    private static func deletedKey(_ account: String, _ storedId: String) -> String { account + "\n" + storedId }

    /// Session deleted: drop every profile's entry for that stored id (this account), and refuse later saves of it.
    func removeEverywhere(account: String, storedId: String) {
        let accountDir = root.appending(path: Self.accountKey(account), directoryHint: .isDirectory)
        let file = Self.safeComponent(storedId) + ".hqt"
        let matches: @Sendable (String) -> Bool = { rel in rel.hasPrefix(Self.accountKey(account) + "/") && rel.hasSuffix("/" + file) }
        state.withLock { s in
            s.invalidation &+= 1
            s.reads = s.reads.filter { $0.key.account != account || $0.key.storedId != storedId }
            s.deleted.insert(Self.deletedKey(account, storedId))
            for key in s.memory.keys where key.account == account && key.storedId == storedId { s.memory[key] = nil }
            for key in s.pending.keys where key.account == account && key.storedId == storedId { s.pending[key] = nil }
            s.memoryOrder.removeAll { $0.account == account && $0.storedId == storedId }
            for rel in s.index.keys where matches(rel) { s.index[rel] = nil }
        }
        io.async { [self] in
            // A write already under way when the lock was taken finished before this (one serial queue): its file and
            // its index line go too.
            loadIndexIfNeeded()
            state.withLock { s in
                for rel in s.index.keys where matches(rel) { s.index[rel] = nil }
                s.indexDirty = true
            }
            let profiles = (try? FileManager.default.contentsOfDirectory(at: accountDir, includingPropertiesForKeys: nil)) ?? []
            for dir in profiles { try? FileManager.default.removeItem(at: dir.appending(path: file)) }
            saveIndexIfNeeded(force: true)
        }
    }

    /// [load-cache] Bot deleted: drop its folder of tails. No tombstone: a new bot may take the name.
    func removeProfile(account: String, profile: String) {
        let p = Self.key(account: account, profile: profile, storedId: "").profile
        let dir = root.appending(path: Self.accountKey(account), directoryHint: .isDirectory)
            .appending(path: Self.safeComponent(p), directoryHint: .isDirectory)
        let prefix = "\(Self.accountKey(account))/\(Self.safeComponent(p))/"
        state.withLock { s in
            s.invalidation &+= 1
            s.reads = s.reads.filter { $0.key.account != account || $0.key.profile != p }
            s.pending = s.pending.filter { !($0.key.account == account && $0.key.profile == p) }
            s.memory = s.memory.filter { !($0.key.account == account && $0.key.profile == p) }
            s.memoryOrder.removeAll { $0.account == account && $0.profile == p }
            s.index = s.index.filter { !$0.key.hasPrefix(prefix) }
        }
        io.async { [self] in
            loadIndexIfNeeded()
            state.withLock { s in
                s.index = s.index.filter { !$0.key.hasPrefix(prefix) }
                s.indexDirty = true
            }
            try? FileManager.default.removeItem(at: dir)
            saveIndexIfNeeded(force: true)
        }
    }

    /// Profile renamed: re-key its entries.
    func renameProfile(account: String, from old: String, to new: String) {
        let oldProfile = Self.key(account: account, profile: old, storedId: "").profile
        let newProfile = Self.key(account: account, profile: new, storedId: "").profile
        guard oldProfile != newProfile else { return }
        let accountKey = Self.accountKey(account)
        let accountDir = root.appending(path: accountKey, directoryHint: .isDirectory)
        let oldDir = accountDir.appending(path: Self.safeComponent(oldProfile), directoryHint: .isDirectory)
        let newDir = accountDir.appending(path: Self.safeComponent(newProfile), directoryHint: .isDirectory)
        let oldPrefix = "\(accountKey)/\(Self.safeComponent(oldProfile))/"
        let newPrefix = "\(accountKey)/\(Self.safeComponent(newProfile))/"
        let movedPending: [(Key, Int)] = state.withLock { s in
            s.invalidation &+= 1
            s.reads = s.reads.filter { $0.key.account != account || ![oldProfile, newProfile].contains($0.key.profile) }
            var moved: [(Key, Int)] = []
            for key in Array(s.pending.keys) where key.account == account && key.profile == oldProfile {
                if let item = s.pending.removeValue(forKey: key) {
                    let next = Key(account: account, profile: newProfile, storedId: key.storedId)
                    s.pending[next] = item
                    moved.append((next, item.generation))
                }
            }
            for key in Array(s.visible) where key.account == account && key.profile == oldProfile {
                s.visible.remove(key)
                s.visible.insert(Key(account: account, profile: newProfile, storedId: key.storedId))
            }
            for key in Array(s.memory.keys) where key.account == account && key.profile == oldProfile {
                let entry = s.memory.removeValue(forKey: key)
                s.memory[Key(account: account, profile: newProfile, storedId: key.storedId)] = entry
            }
            s.memoryOrder = s.memoryOrder.map {
                $0.account == account && $0.profile == oldProfile ? Key(account: account, profile: newProfile, storedId: $0.storedId) : $0
            }
            for rel in Array(s.index.keys) where rel.hasPrefix(oldPrefix) {
                let e = s.index.removeValue(forKey: rel)
                s.index[newPrefix + rel.dropFirst(oldPrefix.count)] = e
            }
            if s.indexLoaded { s.indexDirty = true }
            return moved
        }
        io.async { [self] in
            loadIndexIfNeeded()
            state.withLock { s in
                for rel in Array(s.index.keys) where rel.hasPrefix(oldPrefix) {
                    let e = s.index.removeValue(forKey: rel)
                    s.index[newPrefix + rel.dropFirst(oldPrefix.count)] = e
                }
                s.indexDirty = true
            }
            if FileManager.default.fileExists(atPath: oldDir.path),
               !FileManager.default.fileExists(atPath: newDir.path) {
                try? FileManager.default.moveItem(at: oldDir, to: newDir)
            }
            saveIndexIfNeeded(force: true)
            for (newKey, gen) in movedPending {
                write(newKey, generation: gen)
            }
        }
    }

    /// Sign-out / gateway removed: delete that account's tails (pending writes are dropped first).
    func purge(account: String) {
        let prefix = Self.accountKey(account) + "/"
        state.withLock { s in
            s.invalidation &+= 1
            s.purgeGeneration += 1
            s.reads = s.reads.filter { $0.key.account != account }
            s.purged.insert(account)
            s.pending = s.pending.filter { $0.key.account != account }
            s.memory = s.memory.filter { $0.key.account != account }
            s.memoryOrder.removeAll { $0.account == account }
            s.index = s.index.filter { !$0.key.hasPrefix(prefix) }
        }
        io.sync { [self] in
            loadIndexIfNeeded()
            state.withLock { s in
                s.index = s.index.filter { !$0.key.hasPrefix(prefix) }
                s.indexDirty = true
            }
            try? FileManager.default.removeItem(at: root.appending(path: Self.accountKey(account), directoryHint: .isDirectory))
            saveIndexIfNeeded(force: true)
        }
    }

    /// [13-7] Signed in to the account (again): its chats save their tails once more.
    func reopen(account: String) {
        state.withLock { _ = $0.purged.remove(account) }
    }

    /// Clear everything (connection re-home).
    func purgeAll() {
        state.withLock { s in
            s.invalidation &+= 1
            s.purgeGeneration += 1
            s.reads.removeAll()
            s.pending = [:]; s.memory = [:]; s.memoryOrder = []; s.index = [:]; s.indexLoaded = false; s.indexDirty = false; s.rootExcludedFromBackup = false
        }
        io.sync { [self] in try? FileManager.default.removeItem(at: root) }
    }

    /// Drop decoded entries (memory pressure). Disk is untouched. Answers how many were dropped.
    @discardableResult
    func trimMemory() -> Int {
        state.withLock { s in
            let before = s.memory.count
            s.memory = s.memory.filter { s.visible.contains($0.key) || s.pending[$0.key] != nil }
            s.memoryOrder.removeAll { s.memory[$0] == nil }
            return before - s.memory.count
        }
    }

    /// [diagnostics] Going to the background: keep the `count` most recently used decoded entries, or as many of them
    /// as fit in `bytes` of decoded size, whichever is smaller. The chat on show and anything waiting to be written
    /// are outside both. A decoded entry is taken as three times its file (parsed objects run two to four times
    /// their JSON). Disk is untouched. Answers how many were dropped.
    @discardableResult
    func trimMemory(keeping count: Int, bytes limit: Int) -> Int {
        state.withLock { s in
            var kept = 0, size = 0, dropped = 0
            for key in s.memoryOrder.reversed() {
                if s.visible.contains(key) || s.pending[key] != nil { continue }
                let estimate = (s.index[relativePath(key)]?.bytes ?? 0) * 3
                if kept < count, size + estimate <= limit {
                    kept += 1
                    size += estimate
                } else if s.memory.removeValue(forKey: key) != nil {
                    dropped += 1
                }
            }
            s.memoryOrder.removeAll { s.memory[$0] == nil }
            return dropped
        }
    }

    /// Decoded entries held in memory now (tests and the DEBUG probe).
    var memoryCount: Int { state.withLock { $0.memory.count } }

    /// Total bytes on disk according to the index (tests / diagnostics).
    var diskBytes: Int {
        io.sync {
            let keys = state.withLock { Array($0.pending.keys) }
            for key in keys { write(key, generation: nil) }
            loadIndexIfNeeded()
            saveIndexIfNeeded(force: false)
        }
        return state.withLock { $0.index.values.reduce(0) { $0 + $1.bytes } }
    }
    var entryCount: Int {
        io.sync {
            let keys = state.withLock { Array($0.pending.keys) }
            for key in keys { write(key, generation: nil) }
            loadIndexIfNeeded()
            saveIndexIfNeeded(force: false)
        }
        return state.withLock { $0.index.count }
    }
}
