/// Ordered, bounded selection shared by the recent-photo picker and its confirmation bar.
/// Identifiers stay local to the picker; no photo-library access is needed.
nonisolated struct PhotoSelection: Equatable {
    let limit: Int
    private(set) var identifiers: [String] = []

    init(remaining: Int) {
        limit = max(0, min(AttachmentStaging.maxPerPick, remaining))
    }

    @discardableResult
    mutating func toggle(_ identifier: String) -> Bool {
        if let index = identifiers.firstIndex(of: identifier) {
            identifiers.remove(at: index)
            return true
        }
        guard identifiers.count < limit else { return false }
        identifiers.append(identifier)
        return true
    }

    func number(for identifier: String) -> Int? {
        identifiers.firstIndex(of: identifier).map { $0 + 1 }
    }

    /// Continuous PHPicker callbacks contain the whole selection in tap order.
    mutating func reconcile(_ orderedIdentifiers: [String]) {
        let incoming = Set(orderedIdentifiers)
        for identifier in identifiers where !incoming.contains(identifier) { toggle(identifier) }
        for identifier in orderedIdentifiers where !identifiers.contains(identifier) { toggle(identifier) }
    }

    var buttonTitle: String { buttonTitle(videoCount: 0) }

    func buttonTitle(videoCount: Int) -> String {
        guard identifiers.count == 1 else { return "Attach \(identifiers.count) items" }
        return videoCount == 1 ? "Attach 1 video" : "Attach 1 photo"
    }
}
