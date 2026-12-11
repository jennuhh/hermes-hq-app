// OpenClaw 2026.10.2 Import Sessions capability-gated actions (`sessions.catalog.continue`,
// `sessions.catalog.archive` requiring `confirmNoOtherRunner: true`, and `sessions.catalog.startTerminal`).

import SwiftUI

struct OpenClawImportPreviewActions: View {
    let client: any GatewayClient
    let profile: String
    let session: ForeignSession
    let onOpenChat: (String) -> Void

    @State private var busy = false
    @State private var confirmArchive = false
    @State private var notice: String?
    @State private var errorMessage: String?

    private var handle: OpenClawTranslation.CatalogHandle? {
        OpenClawTranslation.CatalogHandle.decode(session.id)
    }

    var body: some View {
        if let handle, (handle.canContinue == true || handle.canArchive == true || handle.canOpenTerminal == true) {
            VStack(alignment: .leading, spacing: dp(8)) {
                Text("OPENCLAW ACTIONS")
                    .font(Font.hq(.caption, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)

                HStack(spacing: dp(8)) {
                    if handle.canContinue == true {
                        Button(busy ? "Working…" : "Continue Session") {
                            Task { await continueSession(handle) }
                        }
                        .hqBorderedButtonStyle()
                        .disabled(busy)
                    }
                    if handle.canOpenTerminal == true, let cwd = handle.cwd, !cwd.isEmpty {
                        Button("Start Terminal") {
                            Task { await startTerminal(handle, cwd: cwd) }
                        }
                        .hqBorderedButtonStyle()
                        .disabled(busy)
                    }
                    if handle.canArchive == true {
                        Button("Archive", role: .destructive) {
                            confirmArchive = true
                        }
                        .hqBorderedButtonStyle()
                        .disabled(busy)
                    }
                }

                if let notice {
                    Text(notice).font(Font.hq(.caption)).foregroundStyle(Color.hqGreen)
                }
                if let err = errorMessage {
                    Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                }
            }
            .padding(dp(12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: HQPalette.lifted), in: RoundedRectangle(cornerRadius: HQShape.radius(12, .card), style: .continuous))
            .confirmationDialog(
                "Archive External Session?",
                isPresented: $confirmArchive,
                titleVisibility: .visible
            ) {
                Button("Archive (Confirm No Other Runner Active)", role: .destructive) {
                    Task { await archiveSession(handle) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only archive if no other runner is actively using this thread.")
            }
        }
    }

    private func locatorParams(_ handle: OpenClawTranslation.CatalogHandle) -> [String: JSONValue] {
        var p: [String: JSONValue] = [
            "catalogId": .string(handle.catalogId),
            "hostId": .string(handle.hostId),
            "threadId": .string(handle.threadId),
        ]
        if let sh = handle.sourceHomeId, !sh.isEmpty { p["sourceHomeId"] = .string(sh) }
        if !profile.isEmpty && profile != "all" { p["agentId"] = .string(profile) }
        return p
    }

    private func continueSession(_ handle: OpenClawTranslation.CatalogHandle) async {
        busy = true; errorMessage = nil; notice = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.catalog.continue", params: .object(locatorParams(handle)), timeout: .seconds(45))
            if let key = RosterText.trimmed(res["sessionKey"] ?? res["key"]), !key.isEmpty {
                onOpenChat(key)
            } else {
                notice = "Continued session on gateway."
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func archiveSession(_ handle: OpenClawTranslation.CatalogHandle) async {
        busy = true; errorMessage = nil; notice = nil; defer { busy = false }
        var p = locatorParams(handle)
        p["confirmNoOtherRunner"] = .bool(true)
        do {
            _ = try await client.openClawNativeRequest("sessions.catalog.archive", params: .object(p), timeout: .seconds(30))
            notice = "Archived external session."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func startTerminal(_ handle: OpenClawTranslation.CatalogHandle, cwd: String) async {
        busy = true; errorMessage = nil; notice = nil; defer { busy = false }
        let p: [String: JSONValue] = [
            "catalogId": .string(handle.catalogId),
            "hostId": .string(handle.hostId),
            "agentId": .string(profile.isEmpty || profile == "all" ? "main" : profile),
            "cwd": .string(cwd),
        ]
        do {
            let res = try await client.openClawNativeRequest("sessions.catalog.startTerminal", params: .object(p), timeout: .seconds(30))
            let sid = RosterText.trimmed(res["sessionId"] ?? res["id"]) ?? "started"
            notice = "Started terminal (\(sid)). Open Terminal, Browser & Desktop to attach."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}
