import Foundation

/// All three lists must succeed before an empty list can mean “create one”. Never substitute
/// the number's unverified connection (which could be TeXML) when the Voice API read fails.
nonisolated struct PhoneResources: Equatable, Sendable {
    var numbers: [samplehostNumber]
    var apps: [samplehostCallControlAppSummary]
    var assistants: [samplehostAssistant]

    static func read(_ api: samplehostAPI) async throws -> Self {
        let numbers = try await api.phoneNumbers()
        async let apps = api.callControlApps(includingInactive: true)
        async let assistants = api.assistants()
        let connections: [samplehostCallControlAppSummary]
        do { connections = try await apps }
        catch { throw samplehostError.refused("Couldn’t load voice connections. " + phoneMessage(error)) }
        let options: [samplehostAssistant]
        do { options = try await assistants }
        catch { throw samplehostError.refused("Couldn’t load AI assistants. " + phoneMessage(error)) }
        var seenNumbers = Set<String>(), seenApps = Set<String>(), seenAssistants = Set<String>()
        return Self(numbers: numbers.filter { !$0.id.isEmpty && phoneIsE164($0.phone_number) && seenNumbers.insert($0.phone_number).inserted },
                    apps: connections.filter { !$0.id.isEmpty && seenApps.insert($0.id).inserted },
                    assistants: options.filter { !$0.id.isEmpty && seenAssistants.insert($0.id).inserted })
    }

    /// A list entry alone does not tell us whether this assistant can speak on a call
    /// or whether the linked profile is enabled. Verify both before linking a number.
    func verify(_ setup: PhoneSetup, using api: samplehostAPI) async throws -> samplehostAssistantDetail {
        guard let app = apps.first(where: { $0.id == setup.connectionID }), !PhoneConnectionResolver.needsFix(app),
              let profileID = app.outbound?.outbound_voice_profile_id, let assistantID = setup.assistantID else {
            throw samplehostError.refused("Choose an active voice connection and assistant.")
        }
        async let assistant = api.assistant(id: assistantID)
        let profile = try await api.voiceProfile(id: profileID)
        guard profile.id == profileID, profile.enabled == true else {
            throw samplehostError.refused("The outbound voice profile isn’t active. Check the connection in samplehost or choose another one.")
        }
        let detail = try await assistant
        guard detail.enabledFeatures.contains("telephony"), detail.telephony != nil else {
            throw samplehostError.refused("Enable telephony for this assistant in samplehost or choose another assistant.")
        }
        return detail
    }

    func matches(_ setup: PhoneSetup) -> Bool {
        setup.ready && numbers.contains { $0.phone_number == setup.fromNumber && $0.connection_id == setup.connectionID }
            && apps.contains { $0.id == setup.connectionID && !PhoneConnectionResolver.needsFix($0) }
            && assistants.contains { $0.id == setup.assistantID }
    }
}

/// A picker draft contains no credential. An explicit saved choice that disappeared is never
/// silently replaced with some other number or assistant on a different samplehost account.
nonisolated struct PhoneSettingsDraft: Equatable, Sendable {
    var number = ""
    var connection = ""
    var assistant = ""
    var ownerName = ""
    var recordCalls = false
    var sendResults = true

    init(_ saved: PhoneSetup? = nil) {
        guard let saved else { return }
        number = saved.fromNumber ?? ""
        connection = saved.connectionID ?? ""
        assistant = saved.assistantID ?? ""
        ownerName = saved.name
        recordCalls = saved.records
        sendResults = saved.sendsResults
    }

    mutating func reconcile(with resources: PhoneResources, saved: PhoneSetup) {
        if number.isEmpty, saved.fromNumber == nil, resources.numbers.count == 1 {
            number = resources.numbers[0].phone_number
        }
        if !resources.numbers.contains(where: { $0.phone_number == number }) { number = "" }
        if !resources.apps.contains(where: { $0.id == connection }) {
            connection = PhoneConnectionResolver.preferredConnection(for: number, numbers: resources.numbers, apps: resources.apps)
        }
        if assistant.isEmpty, saved.assistantID == nil, resources.assistants.count == 1 {
            assistant = resources.assistants[0].id
        }
        if !resources.assistants.contains(where: { $0.id == assistant }) { assistant = "" }
    }

    func applying(to setup: PhoneSetup, assistantName: String) -> PhoneSetup {
        var next = setup
        next.fromNumber = number
        next.connectionID = connection
        next.assistantID = assistant
        next.assistantName = assistantName
        let name = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        next.ownerName = name.isEmpty ? nil : name
        next.recordCalls = recordCalls
        next.sendResults = sendResults
        return next
    }
}

@MainActor @Observable final class PhoneSettingsModel {
    let controller: PhoneCallController
    private(set) var saved: PhoneSetup?
    private(set) var resources: PhoneResources?
    var draft: PhoneSettingsDraft
    private(set) var activity: String?
    private(set) var error: String?
    private(set) var notice: String?
    private(set) var needsWebhook = false
    private(set) var keyUnavailable = false
    private(set) var damagedSetup = false
    var webhook = ""
    private var createKey = UUID().uuidString
    private var loaded = false
    private var verified = false

    init(controller: PhoneCallController) {
        self.controller = controller
        let current = controller.setup
        saved = current
        draft = PhoneSettingsDraft(current)
    }

    var busy: Bool { activity != nil || controller.changingSetup }
    var canChange: Bool { !keyUnavailable && !busy && !controller.hasActiveCall }
    var number: samplehostNumber? { resources?.numbers.first { $0.phone_number == draft.number } }
    var app: samplehostCallControlAppSummary? { resources?.apps.first { $0.id == draft.connection } }
    var assistant: samplehostAssistant? { resources?.assistants.first { $0.id == draft.assistant } }
    var needsFix: Bool { app.map(PhoneConnectionResolver.needsFix) == true }
    var needsLink: Bool { number != nil && app != nil && number?.connection_id != draft.connection }
    var changed: Bool { draft != PhoneSettingsDraft(saved) }
    var canSave: Bool {
        canChange && number != nil && app != nil && assistant != nil && !needsFix
            && (changed || needsLink || controller.setupNeedsAttention)
    }
    var ready: Bool {
        guard let saved else { return false }
        return verified && !changed && !controller.setupNeedsAttention && resources?.matches(saved) == true
    }
    var status: String {
        if keyUnavailable { return "Can’t Access Keychain" }
        guard let saved else { return "Not Connected" }
        guard let resources else { return activity != nil ? "Checking Setup…" : "Couldn’t Check Setup" }
        if ready { return "Ready" }
        if saved.ready, !verified, activity != nil { return "Checking Setup…" }
        if saved.ready && (!resources.matches(saved) || controller.setupNeedsAttention) { return "Setup Needs Attention" }
        if saved.ready && changed { return "Unsaved Changes" }
        if saved.ready && !verified { return "Couldn’t Check Setup" }
        return "Finish Setup"
    }
    var guidance: String? {
        guard let resources, saved != nil else { return nil }
        if resources.numbers.isEmpty { return "No active phone numbers. Get a voice number in samplehost, then refresh here." }
        if number == nil { return "Choose the number you want people to see when you call." }
        if resources.apps.isEmpty { return "Create a voice connection for this number." }
        if app == nil { return "Choose a Voice API connection for this number." }
        if app?.active == false { return "This voice connection is off. Repair it or choose another connection." }
        if needsFix { return "The voice connection needs an HTTPS webhook and an outbound voice profile." }
        if resources.assistants.isEmpty { return "Create an assistant to speak on your calls." }
        if assistant == nil { return "Choose the assistant that will speak on your calls." }
        if needsLink { return "Save to link this number to the selected voice connection." }
        if controller.setupNeedsAttention && !changed { return "Use Check My Setup to see which settings need attention." }
        if canSave { return "Save these settings before placing a call." }
        if ready { return "Open a chat and choose ⋯ › Phone Call, or ask your bot to call someone." }
        return nil
    }

    static func cleanedKey(_ input: String) -> String? {
        // Foundation's whitespace set also discards invisible U+200B. Only trim ordinary paste separators.
        let key = input.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return key
    }

    func chooseNumber(_ number: String) {
        guard let resources else { return }
        draft.number = number
        draft.connection = PhoneConnectionResolver.preferredConnection(for: number, numbers: resources.numbers,
                                                                       apps: resources.apps, current: draft.connection)
    }

    func load(force: Bool = false) async {
        guard !busy else { return }
        let current: PhoneSetup?
        do {
            current = try controller.readSetup()
            keyUnavailable = false
            damagedSetup = false
        } catch {
            keyUnavailable = true
            damagedSetup = error as? PhoneKeyStoreError == .unreadable
            verified = false
            loaded = false
            resources = nil
            self.error = damagedSetup
                ? "HQ couldn’t read the saved phone settings. Try again, or disconnect to start over."
                : "HQ couldn’t read the saved key. Unlock this device and try again."
            return
        }
        // Returning from Check My Setup can resolve an earlier failed read without a local edit.
        guard force || !loaded || saved != current || (current?.ready == true && !verified) else { return }
        if current != saved {
            saved = current
            draft = PhoneSettingsDraft(current)
            resources = nil
        }
        loaded = true
        error = nil
        guard let current else { return }
        verified = false
        activity = "Loading samplehost settings…"
        defer { activity = nil }
        notice = nil
        do {
            let api = controller.makeAPI(current.apiKey)
            let values = try await PhoneResources.read(api)
            try Task.checkCancellation()
            try controller.checkSetup(current)
            resources = values
            draft.reconcile(with: values, saved: current)
            if values.matches(current) {
                do {
                    _ = try await values.verify(current, using: api)
                    try controller.checkSetup(current)
                    verified = true
                    controller.noteSetupProblem(false, for: current)
                } catch {
                    if Task.isCancelled { loaded = false; return }
                    self.error = phoneMessage(error)
                    switch error as? samplehostError {
                    case .refused, .notFound, .badKey, .forbidden: controller.noteSetupProblem(true, for: current)
                    default: break
                    }
                }
            } else if current.ready {
                controller.noteSetupProblem(true, for: current)
            }
        } catch {
            if Task.isCancelled { loaded = false; return }
            resources = nil
            self.error = phoneMessage(error)
            if error as? samplehostError == .badKey { controller.noteSetupProblem(true, for: current) }
        }
    }

    /// All writes originate in explicit actions. Separate network errors from an empty account.
    private func perform(_ label: String, _ action: () async throws -> Void) async {
        guard !busy else { return }
        activity = label
        error = nil
        notice = nil
        defer { activity = nil }
        do { try await controller.changeSetup(from: saved, action) }
        catch { self.error = phoneMessage(error) }
    }

    /// Connect and Replace Key are read-only at samplehost. Keep the previous credential and choices
    /// until all reads have succeeded. A new key for another account requires reviewing the picks.
    func connect(_ input: String) async {
        guard let key = Self.cleanedKey(input) else { error = "Paste the API key without spaces."; return }
        await perform("Checking your key…") {
            let api = controller.makeAPI(key)
            let values = try await PhoneResources.read(api)
            let replacing = saved != nil
            var next = saved ?? PhoneSetup(apiKey: key)
            next.apiKey = key
            if values.matches(next) {
                _ = try await values.verify(next, using: api)
            } else {
                next.fromNumber = nil
                next.connectionID = nil
                next.assistantID = nil
                next.assistantName = nil
            }
            try controller.saveSetup(next, replacing: saved)
            saved = next
            resources = values
            verified = next.ready
            draft = PhoneSettingsDraft(next)
            draft.reconcile(with: values, saved: next)
            resetCreation()
            loaded = true
            if replacing { notice = "Key replaced. Your local call history is unchanged." }
        }
    }

    func clearFeedback() {
        notice = nil
        error = nil
    }

    func setSharing(_ enabled: Bool) {
        guard let saved else { return }
        do {
            self.saved = try controller.setSharing(enabled, replacing: saved)
            draft.sendResults = enabled
        } catch { self.error = phoneMessage(error) }
    }

    func save() async {
        guard canSave else { return }
        await perform("Saving call settings…") { try await saveSelection() }
    }

    private func saveSelection() async throws {
        guard let saved, let resources, let number, let app, !needsFix, let assistant else { return }
        let next = draft.applying(to: saved, assistantName: assistant.name)
        guard next.name.count <= PhoneProposal.maxName, !next.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw samplehostError.refused("Use a short name on one line.")
        }
        let api = controller.makeAPI(next.apiKey)
        let detail: samplehostAssistantDetail
        do {
            detail = try await resources.verify(next, using: api)
        } catch {
            if saved.ready, saved.assistantID == assistant.id, saved.connectionID == app.id {
                switch error as? samplehostError {
                case .refused, .notFound, .badKey, .forbidden: controller.noteSetupProblem(true, for: saved)
                default: break
                }
            }
            throw error
        }
        try controller.checkSetup(saved)
        do {
            if number.connection_id != app.id {
                let updated = try await api.assignNumberConnection(number, connectionID: app.id)
                updateNumber(updated)
                try controller.checkSetup(saved)
            }
            try await api.prepareAssistantForCall(detail: detail, recording: next.records)
            try controller.saveSetup(next, replacing: saved)
        } catch {
            if saved.ready && (saved.assistantID == assistant.id || saved.fromNumber == number.phone_number) {
                controller.noteSetupProblem(true, for: saved)
            }
            throw error
        }
        self.saved = next
        verified = true
        draft = PhoneSettingsDraft(next)
        notice = "Call settings saved."
    }

    func createAssistant() async {
        guard let saved, resources != nil else { return }
        await perform("Creating assistant…") {
            let created = try await controller.makeAPI(saved.apiKey).createAssistant(idempotencyKey: createKey)
            try controller.checkSetup(saved)
            guard !created.id.isEmpty else { throw samplehostError.unexpected(200) }
            if resources?.assistants.contains(where: { $0.id == created.id }) == false {
                resources?.assistants.append(created)
            }
            draft.assistant = created.id
            notice = "Created \(created.name)."
            // The first dedicated assistant is already configured for this number. Never change
            // an existing number assignment, assistant or saved setup as a side effect of Create.
            if !saved.ready && number != nil && app != nil && !needsLink && !needsFix {
                try await saveSelection()
            }
        }
    }

    func configureConnection(repair: Bool) async {
        guard let saved, let number, let resources, repair ? needsFix : resources.apps.isEmpty else { return }
        let url = needsWebhook ? webhook.trimmingCharacters(in: .whitespacesAndNewlines) : PhoneLimits.voiceWebhookURL
        guard samplehostHasValidWebhookURL(url) else { error = "Enter an HTTPS webhook URL you control."; return }
        await perform(repair ? "Repairing connection…" : "Creating connection…") {
            let api = controller.makeAPI(saved.apiKey)
            do {
                let connectionID: String
                if repair {
                    let result = try await api.repairVoiceConnection(connectionID: draft.connection, for: number, webhookURL: url)
                    connectionID = result.connectionID
                } else {
                    let result = try await api.provisionVoiceConnection(for: number, webhookURL: url)
                    connectionID = result.app.id
                }
                draft.connection = connectionID
                needsWebhook = false
                webhook = ""
                let updated = try await PhoneResources.read(api)
                try controller.checkSetup(saved)
                self.resources = updated
                guard let app, !needsFix, !needsLink else {
                    throw samplehostError.refused("samplehost hasn’t confirmed the new connection. Refresh and check the number link.")
                }
                notice = "Voice connection “\(app.application_name ?? app.id)” is linked."
                if saved.ready && !updated.matches(saved) { controller.noteSetupProblem(true, for: saved) }
            } catch {
                // The app may already exist even when linking its number failed. Re-read before
                // allowing another creation so Retry can finish the link without creating a duplicate.
                let words = phoneMessage(error).lowercased()
                if words.contains("webhook") || words.contains("10003") { needsWebhook = true }
                self.resources = try? await PhoneResources.read(api)
                if let refreshed = self.resources {
                    draft.reconcile(with: refreshed, saved: saved)
                    if saved.ready && !refreshed.matches(saved) { controller.noteSetupProblem(true, for: saved) }
                }
                throw error
            }
        }
    }

    func optimize() async {
        guard let saved, let id = saved.assistantID, !changed else { return }
        await perform("Optimizing assistant…") {
            try await controller.makeAPI(saved.apiKey).optimizeAssistant(id: id, recording: saved.records)
            notice = "Assistant updated for smoother calls."
        }
    }

    func disconnect() {
        guard !busy else { return }
        do {
            if damagedSetup { try controller.disconnectUnreadableSetup() }
            else if let saved { try controller.disconnect(saved) }
            else { return }
            keyUnavailable = false
            damagedSetup = false
            self.saved = nil
            verified = false
            resources = nil
            draft = PhoneSettingsDraft()
            resetCreation()
            error = nil
            notice = nil
        } catch { self.error = phoneMessage(error) }
    }

    private func resetCreation() {
        createKey = UUID().uuidString
        webhook = ""
        needsWebhook = false
    }

    private func updateNumber(_ number: samplehostNumber) {
        if let index = resources?.numbers.firstIndex(where: { $0.id == number.id }) {
            resources?.numbers[index] = number
        }
    }
}
