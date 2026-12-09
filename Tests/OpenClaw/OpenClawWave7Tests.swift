// Unit tests for OpenClaw Wave 7 (Domain 5: Gateway Control & Vitals, Devices/SetupCode, Updates, Structured Logs,
// Backup & Storage, Environments/Workers & Crabbox, Worktrees/Projects, Portals, Live Terminal UTF-16 seq tracker,
// Screencast binary frame decoder, Desktop closed-object credentials, and Terminal capability flags).

import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw Wave 7 Domain 5 (Gateway Control, Systems, Worktrees, Portals, Live Workspace, Debug)")
struct OpenClawWave7Tests {

    @Test("Wave 7 adds terminal-offset-seq, terminal-session-metadata, and terminal-upload-path-style caps and allows Wave 7 methods")
    func terminalCapsAndAllowlist() {
        #expect(OpenClawFrame.defaultCaps.contains("terminal-offset-seq"))
        #expect(OpenClawFrame.defaultCaps.contains("terminal-session-metadata"))
        #expect(OpenClawFrame.defaultCaps.contains("terminal-upload-path-style"))

        #expect(OpenClawGatewayClient.isNativeOpenClawMethod("gateway.identity.get"))
        #expect(OpenClawGatewayClient.isNativeOpenClawMethod("computer.status"))
        #expect(OpenClawGatewayClient.isNativeOpenClawMethod("set-heartbeats"))
        #expect(OpenClawGatewayClient.isNativeOpenClawMethod("system-event"))
        #expect(OpenClawGatewayClient.isNativeOpenClawMethod("wake"))
        // Safety denylist still hard-blocks stop, suspend, push.web, and force worker destroy!
        #expect(OpenClawSafetyPolicy.denylistedReason(method: "gateway.stop.request", params: .object([:])) != nil)
        #expect(OpenClawSafetyPolicy.denylistedReason(method: "gateway.suspend.prepare", params: .object([:])) != nil)
        #expect(OpenClawSafetyPolicy.denylistedReason(method: "environments.destroy", params: .object(["environmentId": .string("w1"), "force": .bool(true)])) != nil)
    }

    @Test("Devices & Updates read operatorLabel, parse setupStatus completion, omit bootstrapProfile only on fullAdmin, and check ok == false")
    func devicesAndUpdatesContracts() {
        let label = OpenClawDevicesUpdatesSupport.resolvedDeviceLabel(
            .object(["operatorLabel": .string("Studio Mac"), "displayName": .string("mac-01")]),
            fallbackId: "dev-1"
        )
        #expect(label == "Studio Mac")

        let limited = OpenClawDevicesUpdatesSupport.buildSetupCodeParams(profile: .limited, includeQr: true, preferRemoteUrl: false, joinUrl: true)
        #expect(limited["bootstrapProfile"]?.string == "limited")
        #expect(limited["joinUrl"]?.bool == true)

        let admin = OpenClawDevicesUpdatesSupport.buildSetupCodeParams(profile: .fullAdmin)
        #expect(admin["bootstrapProfile"] == nil)

        let comp = OpenClawDevicesUpdatesSupport.parseSetupStatus(.object([
            "completion": .object(["deviceId": .string("d2"), "displayName": .string("Otto iPad")]),
        ]))
        #expect(comp.completed == true)
        #expect(comp.displayName == "Otto iPad")

        // update.run & update.hold MUST NOT report success when ok == false
        let failedRun = OpenClawDevicesUpdatesSupport.evaluateUpdateRunResult(.object([
            "ok": .bool(false),
            "result": .object(["status": .string("skipped"), "reason": .string("Dirty git tree")]),
        ]))
        #expect(failedRun.ok == false)
        #expect(failedRun.message == "Dirty git tree")

        #expect(OpenClawDevicesUpdatesSupport.evaluateUpdateHoldResult(.object(["ok": .bool(false)])) == false)
        #expect(OpenClawDevicesUpdatesSupport.evaluateUpdateHoldResult(.object(["ok": .bool(true)])) == true)
    }

    @Test("Structured log parser strips ANSI, parses tslog JSON, and computes latency percentiles")
    func structuredLogsAndLatency() {
        let jsonLine = #"{"0":"\u001b[31mDisk full\u001b[0m","_meta":{"logLevelName":"ERROR","name":"storage"},"time":"2026-12-08T12:00:00Z"}"#
        let parsed = OpenClawLogSupport.parseLogLine(jsonLine, id: 1)
        #expect(parsed.level == .error)
        #expect(parsed.subsystem == "storage")
        #expect(parsed.message == "Disk full")
        #expect(parsed.timestamp == "2026-12-08T12:00:00Z")

        let stats = OpenClawGatewayVitalsSupport.computeLatencyStats([10, 20, 30, 40, 100])
        #expect(stats?.latestMs == 100)
        #expect(stats?.avgMs == 40)
        #expect(stats?.p50Ms == 30)
        #expect(stats?.p95Ms == 100)
    }

    @Test("Backup parses numeric epoch-ms createdAt, pushFailed, location.storedBytes, and schedules[]; workers gate destroy on worker only")
    func backupsWorkersWorktreesAndPortals() {
        let snap = OpenClawSystemsSupport.parseBackupStatus(.object([
            "targets": .array([
                .object([
                    "kind": .string("git"),
                    "target": .string("memory"),
                    "namespace": .string("otto"),
                    "latest": .object([
                        "status": .string("ok"),
                        "createdAt": .number(1_733_600_000_000),
                        "pushFailed": .bool(true),
                        "location": .object(["storedBytes": .number(4096)]),
                    ]),
                ]),
            ]),
            "schedules": .array([
                .object(["id": .string("sched-1"), "mode": .string("git"), "target": .string("memory"), "enabled": .bool(true), "everyMs": .number(3600000)]),
            ]),
            "locations": .array([
                .object(["name": .string("offsite"), "provider": .string("s3"), "encrypted": .bool(true)]),
            ]),
        ]))
        #expect(snap.targets.count == 1)
        #expect(snap.targets[0].createdAtMs == 1_733_600_000_000)
        #expect(snap.targets[0].pushFailed == true)
        #expect(snap.targets[0].hasWarningOrFailure == true)
        #expect(snap.targets[0].storedBytes == 4096)
        #expect(snap.schedules.first?.mode == "git")
        #expect(snap.locations.first?.encrypted == true)

        // Worker destroy strictly gated on type == "worker" and NEVER sends force: true
        #expect(OpenClawSystemsSupport.canDestroyEnvironment(type: "worker") == true)
        #expect(OpenClawSystemsSupport.canDestroyEnvironment(type: "node") == false)
        #expect(OpenClawSystemsSupport.canDestroyEnvironment(type: "local") == false)
        let destroyParams = OpenClawSystemsSupport.buildDestroyEnvironmentParams(environmentId: "w-1")
        #expect(destroyParams["force"] == nil)

        // Crabbox pin uses checkpointId + pinned (strict keys)
        let pin = OpenClawSystemsSupport.buildCrabboxPinParams(checkpointId: "cp-1", pinned: true)
        #expect(pin["checkpointId"]?.string == "cp-1")
        #expect(pin["pinned"]?.bool == true)

        // Worktrees split active vs removedAt and detect removed == false with snapshotError
        let wts = OpenClawSystemsSupport.parseWorktrees(.object([
            "worktrees": .array([
                .object(["id": .string("wt-1"), "name": .string("active"), "branch": .string("feat/a"), "baseRef": .string("main")]),
                .object(["id": .string("wt-2"), "name": .string("old"), "branch": .string("feat/b"), "removedAt": .number(1_733_600_000_000)]),
            ]),
        ]))
        #expect(wts[0].isRemoved == false)
        #expect(wts[1].isRemoved == true)
        let rm = OpenClawSystemsSupport.evaluateWorktreeRemoveResult(.object([
            "removed": .bool(false),
            "snapshotError": .string("untracked large binary"),
        ]))
        #expect(rm.removed == false)
        #expect(rm.snapshotError == "untracked large binary")

        // Portals separate authenticated `url` from stripped `displayUrl` (no `openclaw_portal` token leak!)
        let portals = OpenClawSystemsSupport.parsePortals(.object([
            "portals": .array([
                .object([
                    "id": .string("p1"),
                    "title": .string("Vite Dev"),
                    "port": .number(5173),
                    "publicUrl": .string("https://gw.example.com/portal/p1"),
                    "url": .string("https://gw.example.com/portal/p1?openclaw_portal=topsecret99"),
                    "tokenQuery": .string("openclaw_portal=topsecret99"),
                ]),
            ]),
        ]))
        #expect(portals.count == 1)
        #expect(portals[0].hasWriteAccess == true)
        #expect(!portals[0].displayUrl.contains("topsecret99"))
        #expect(portals[0].authenticatedUrl?.contains("openclaw_portal=topsecret99") == true)
    }

    @Test("Terminal seq tracker counts UTF-16 code units, deduplicates replay, trims overlap, and detects dropIfSlow gaps")
    func terminalUtf16SeqTracker() {
        var tracker = OpenClawTerminalSeqTracker(attachSeq: 10)
        // Duplicate chunk already in replay buffer (end == 10 <= 10)
        #expect(tracker.receive(data: "abc", seq: 7) == .duplicate)
        // Partial overlap with UTF-16 emoji (😀 is 2 UTF-16 code units!)
        #expect(tracker.receive(data: "ab😀", seq: 8) == .emit("😀"))
        #expect(tracker.expectedSeq == 12)
        // Exact continuation
        #expect(tracker.receive(data: "ok", seq: 12) == .emit("ok"))
        #expect(tracker.expectedSeq == 14)
        // Forward gap (`dropIfSlow: true` dropped bytes 14..<20) -> MUST re-attach!
        #expect(tracker.receive(data: "later", seq: 20) == .needsReattach)
    }

    @Test("Screencast decoder parses [uint32be len][JSON][JPEG] and Desktop sends closed-object credentials without kind")
    func screencastAndDesktopContracts() {
        let headerJSON = #"{"url":"https://example.com","cssWidth":1440,"cssHeight":900,"scrollX":0,"scrollY":120,"ts":1733600000}"#
        let headerData = Data(headerJSON.utf8)
        var len = UInt32(headerData.count).bigEndian
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        var packet = Data(bytes: &len, count: 4)
        packet.append(headerData)
        packet.append(jpegBytes)

        let frame = OpenClawLiveSupport.parseScreencastBinaryFrame(packet)
        #expect(frame?.url == "https://example.com")
        #expect(frame?.cssWidth == 1440)
        #expect(frame?.cssHeight == 900)
        #expect(frame?.jpeg == jpegBytes)

        // Desktop observe credentials: closed object `{ username?, password? }`, NEVER `kind`!
        let params = OpenClawLiveSupport.buildDesktopObserveParams(
            sourceKind: "host", control: true, username: "otto", password: "secret"
        )
        #expect(params?["credentials"]?["username"]?.string == "otto")
        #expect(params?["credentials"]?["password"]?.string == "secret")
        #expect(params?["credentials"]?["kind"] == nil)

        let credErr = RPCError(
            code: 4001,
            message: "Credentials needed",
            data: .object(["auth": .string("ard-account")]),
            openClaw: OpenClawErrorMeta(code: "UNAUTHORIZED", detailCode: "DESKTOP_CREDENTIALS_REQUIRED")
        )
        let req = OpenClawLiveSupport.desktopCredentialsRequirement(from: credErr)
        #expect(req.required == true)
        #expect(req.authHint == "ard-account")
    }
}
