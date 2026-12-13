// Unit tests for OpenClaw Wave 6 (Domain 4: Skills & Library & Tools, Skill Workshop,
// Plugins & Consent, MCP Servers & Apps, Channels & WhatsApp QR & DM Pairing, + live inventory cap).

import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw Wave 6 Domain 4 (Skills, Workshop, Plugins, MCP, Channels)")
struct OpenClawWave6Tests {

    @Test("Skills keeps session tools and library pins with the chosen agent")
    @MainActor func scopedTools() async {
        let fake = FakeOpenClawNativeClient()
        let model = OpenClawSkillsModel(client: fake, account: fake.account, agentId: "otto")
        fake.on("sessions.list") { params, _ in
            #expect(params["agentId"] == "otto")
            return ["sessions": [["key": "agent:ivy:main"], ["key": "agent:otto:main", "customName": "Report"],
                                 ["key": "agent:otto:main"], ["key": "other", "agentId": "ivy"]]]
        }
        fake.on("tools.catalog") { _, _ in
            ["agentId": "otto", "profiles": [["id": "full", "label": "Full"]],
             "groups": [["id": "full", "tools": [["id": "write", "defaultProfiles": ["full"]]]]]]
        }
        await model.loadTools()
        #expect(model.effectiveSessionChoices.map(\.label) == ["Report"])
        #expect(model.toolProfiles == ["Full"])
        #expect(model.toolGroups.first?.tools.first?.summary == "Full")
        #expect(model.toolGroups.first?.tools.first?.hasDetails == false)
        model.selectedEffectiveSessionKey = "agent:otto:main"
        model.librarySessionKey = model.selectedEffectiveSessionKey
        model.pinnedLibraryIds = ["sample"]
        fake.on("tools.effective") { _, _ in throw MenusError("Temporarily unavailable.") }
        await model.loadTools()
        #expect(model.toolsError != nil)
        #expect(model.toolGroups.isEmpty)
        #expect(model.toolProfiles.isEmpty)
        fake.on("tools.effective") { params, _ in
            #expect(params["sessionKey"] == "agent:otto:main")
            return ["agentId": "otto", "profile": "minimal",
                    "groups": [["id": "limited", "tools": [["id": "read", "parameters": [["name": "path"]]]]]]]
        }
        await model.loadTools()
        #expect(model.toolsError == nil)
        #expect(model.toolProfiles == ["minimal"])
        #expect(model.toolGroups.first?.tools.first?.summary == "1 parameter")
        #expect(model.toolGroups.first?.tools.first?.hasDetails == true)
        #expect(model.toolGroups.first?.tools.map(\.id) == ["read"])
        model.selectedAgentId = "ivy"
        #expect(model.toolGroups.isEmpty)
        #expect(model.selectedEffectiveSessionKey.isEmpty)
        #expect(model.effectiveSessionChoices.isEmpty)
        #expect(model.librarySessionKey.isEmpty)
        #expect(model.pinnedLibraryIds.isEmpty)
    }

    @Test("Wave 6 capability includes skill-curator-live-inventory without adding redundant plugin-approvals")
    func capabilitiesIncludeSkillCurator() {
        #expect(OpenClawFrame.defaultCaps.contains("skill-curator-live-inventory"))
        #expect(!OpenClawFrame.defaultCaps.contains("plugin-approvals"))
    }

    @Test("Skills support keys ClawHub by installRef, filters missing bins, validates library slugs, and builds exact update params")
    func skillsSupportContracts() {
        // Two publishers with identical slug `deploy` must NOT collide when keyed by installRef
        let items = OpenClawSkillsSupport.parseHubResults([
            .object(["slug": .string("deploy"), "installRef": .string("@otto/deploy"), "displayName": .string("Otto Deploy")]),
            .object(["slug": .string("deploy"), "installRef": .string("@ivy/deploy"), "displayName": .string("Ivy Deploy"), "installOnly": .bool(true)]),
            .object(["slug": .string("external"), "installRef": .string("skills-sh:wren/external"), "displayName": .string("Ext")]),
        ])
        #expect(items.count == 3)
        #expect(items[0].id == "@otto/deploy")
        #expect(items[0].canFetchDetail == true)
        #expect(items[1].id == "@ivy/deploy")
        #expect(items[1].canFetchDetail == false) // installOnly skips skills.detail
        #expect(items[2].canFetchDetail == false) // skills-sh: skips skills.detail

        // Missing requirements & matching local dependency installers
        let missing = OpenClawSkillsSupport.parseMissingRequirements(.object([
            "bins": .array([.string("rg")]),
            "anyBins": .array([.string("fd"), .string("fdfind")]),
            "env": .array([.string("API_KEY")]),
        ]))
        #expect(missing.summary?.contains("rg") == true)
        #expect(missing.summary?.contains("fd | fdfind") == true)

        let opts = [
            OpenClawSkillsSupport.InstallOption(id: "brew-rg", kind: "brew", label: "Install rg", bins: ["rg"]),
            OpenClawSkillsSupport.InstallOption(id: "brew-jq", kind: "brew", label: "Install jq", bins: ["jq"]),
        ]
        let matched = OpenClawSkillsSupport.matchingInstallOptions(opts, missing: missing)
        #expect(matched.map(\.id) == ["brew-rg"])

        // skills.install MUST send installRef as slug
        let inst = OpenClawSkillsSupport.buildClawHubInstallParams(installRef: "@otto/deploy", version: "1.2.0", agentId: "otto", timeoutMs: 90_000)
        #expect(inst["source"]?.string == "clawhub")
        #expect(inst["slug"]?.string == "@otto/deploy")
        #expect(inst["timeoutMs"]?.int == 90_000)

        // skills.update config variant never sends agentId, and apiKey: "" only on explicit removal
        let cfg = OpenClawSkillsSupport.buildConfigUpdateParams(skillKey: "my-skill", enabled: true, apiKey: "")
        #expect(cfg["agentId"] == nil)
        #expect(cfg["apiKey"]?.string == "")

        // skills.update ClawHub variant is slug XOR all: true (and nil when neither is provided)
        #expect(OpenClawSkillsSupport.buildClawHubUpdateParams(agentId: "otto", slug: nil, all: false) == nil)
        let allUp = OpenClawSkillsSupport.buildClawHubUpdateParams(agentId: "otto", slug: "ignored", all: true)
        #expect(allUp?["all"]?.bool == true)
        #expect(allUp?["slug"] == nil)
        let oneUp = OpenClawSkillsSupport.buildClawHubUpdateParams(agentId: "otto", slug: "deploy", all: false)
        #expect(oneUp?["slug"]?.string == "deploy")
        #expect(oneUp?["all"] == nil)

        // Library slug validation
        #expect(OpenClawSkillsSupport.isValidLibrarySlug("code-review-2"))
        #expect(!OpenClawSkillsSupport.isValidLibrarySlug("-bad"))
        #expect(!OpenClawSkillsSupport.isValidLibrarySlug("Bad_Slug"))
    }

    @Test("Workshop support builds strict create/update/requestRevision params, parses scan & outcomes, and computes diff")
    func workshopSupportContracts() {
        // create requires non-empty description and never sends skillName/reason
        #expect(OpenClawWorkshopSupport.buildCreateParams(agentId: "otto", name: "triage", description: "", content: "# Skill") == nil)
        let created = OpenClawWorkshopSupport.buildCreateParams(
            agentId: "otto", name: "triage", description: "Bug triage helper", content: "# Triage", goal: "Faster triage"
        )
        #expect(created?["name"]?.string == "triage")
        #expect(created?["description"]?.string == "Bug triage helper")
        #expect(created?["skillName"] == nil)
        #expect(created?["reason"] == nil)

        // update uses skillName (not name)
        let updated = OpenClawWorkshopSupport.buildUpdateParams(agentId: "otto", skillName: "triage", content: "# Triage v2")
        #expect(updated?["skillName"]?.string == "triage")
        #expect(updated?["name"] == nil)

        // requestRevision requires sessionKey + expectedRevisionHash + idempotencyKey
        #expect(OpenClawWorkshopSupport.buildRequestRevisionParams(
            agentId: "otto", proposalId: "p1", expectedRevisionHash: "h1", instructions: "Refine", sessionKey: ""
        ) == nil)
        let rev = OpenClawWorkshopSupport.buildRequestRevisionParams(
            agentId: "otto", proposalId: "p1", expectedRevisionHash: "h1", instructions: "Refine", sessionKey: "agent:otto:main", idempotencyKey: "k1"
        )
        #expect(rev?["sessionKey"]?.string == "agent:otto:main")
        #expect(rev?["expectedRevisionHash"]?.string == "h1")
        #expect(rev?["idempotencyKey"]?.string == "k1")

        // Scan, evaluation outcomes, events, and client-side unified diff
        let record: JSONValue = .object([
            "scan": .object([
                "state": .string("clean"),
                "critical": .number(0),
                "warn": .number(1),
                "info": .number(2),
                "findings": .array([.object(["severity": .string("warn"), "message": .string("Shell call")])]),
            ]),
            "evaluation": .object([
                "outcomes": .array([
                    .object([
                        "pluginId": .string("eval-core"),
                        "evaluatorId": .string("lint"),
                        "status": .string("completed"),
                        "result": .object(["decision": .string("pass"), "summary": .string("All checks passed")]),
                    ]),
                ]),
            ]),
        ])
        let scan = OpenClawWorkshopSupport.parseScan(record)
        #expect(scan?.state == "clean")
        #expect(scan?.warn == 1)
        #expect(scan?.findings == ["[warn] Shell call"])

        let outcomes = OpenClawWorkshopSupport.parseEvaluationOutcomes(record)
        #expect(outcomes.count == 1)
        #expect(outcomes[0].decision == "pass")
        #expect(outcomes[0].summary == "All checks passed")

        let evStr = OpenClawWorkshopSupport.formatLifecycleEvent(.object([
            "sequence": .number(3),
            "type": .string("approved"),
            "actor": .object(["type": .string("operator"), "id": .string("otto")]),
        ]))
        #expect(evStr.contains("#3"))
        #expect(evStr.contains("approved"))
        #expect(evStr.contains("operator:otto"))

        let diff = OpenClawWorkshopSupport.computeUnifiedLineDiff(oldText: "line1\nold", newText: "line1\nnew")
        #expect(diff.contains("- old"))
        #expect(diff.contains("+ new"))

        let revErr = RPCError(code: 4000, message: "Stale", data: .object(["code": .string("SKILL_PROPOSAL_REVISION_CHANGED")]))
        #expect(OpenClawWorkshopSupport.isRevisionChanged(revErr))
    }

    @Test("Plugins support extracts capability consent & install policy warnings and honors unavailable action")
    func pluginsSupportContracts() {
        let consentErr = RPCError(code: 4000, message: "Consent required", data: .object([
            "capabilityConsentCode": .string("PLUGIN_CAPABILITY_CONSENT_REQUIRED"),
            "pluginId": .string("workboard"),
            "reviewToken": .string("rev-tok-123"),
            "widened": .object(["exec": .array([.string("shell")])]),
        ]))
        let challenge = OpenClawPluginsSupport.extractCapabilityConsent(consentErr)
        #expect(challenge?.pluginId == "workboard")
        #expect(challenge?.reviewToken == "rev-tok-123")
        #expect(challenge?.widened == true)

        // Wire sends lowercase `"install_policy_warning_acknowledgement_required"`!
        let policyErr = RPCError(code: 4000, message: "Policy warning", data: .object([
            "installPolicyCode": .string("install_policy_warning_acknowledgement_required"),
        ]))
        #expect(OpenClawPluginsSupport.needsInstallPolicyWarningAck(policyErr))

        #expect(OpenClawPluginsSupport.buildCatalogInstallParams(
            localAction: "unavailable", localInstallSource: nil, packageName: nil, pluginId: nil, catalogId: "x"
        ) == nil)

        let claw = OpenClawPluginsSupport.buildCatalogInstallParams(
            localAction: "install", localInstallSource: "clawhub", packageName: "@openclaw/workboard", pluginId: "workboard", catalogId: "workboard",
            acknowledgePolicyWarning: true, reviewToken: "rev-tok-123"
        )
        #expect(claw?["source"]?.string == "clawhub")
        #expect(claw?["packageName"]?.string == "@openclaw/workboard")
        #expect(claw?["acknowledgeInstallPolicyWarning"]?.bool == true)
        #expect(claw?["acknowledgeCapabilities"]?["reviewToken"]?.string == "rev-tok-123")
    }

    @Test("MCP support validates names, parses quoted stdio args, redacts URLs, gates OAuth, and builds canonical patches")
    func mcpSupportContracts() {
        #expect(OpenClawMCPSupport.isValidServerName("linear-mcp_1.0"))
        #expect(!OpenClawMCPSupport.isValidServerName("-bad"))
        #expect(!OpenClawMCPSupport.isValidServerName("has space"))

        let args = OpenClawMCPSupport.splitShellArgs("--dir \"/Users/me/My Project\" 'hello world' --flag=1")
        #expect(args == ["--dir", "/Users/me/My Project", "hello world", "--flag=1"])

        let redacted = OpenClawMCPSupport.redactURL("https://user:supersecret@mcp.example.com/v1?api_key=abc123&mode=read")
        #expect(!redacted.contains("supersecret"))
        #expect(!redacted.contains("abc123"))
        #expect(redacted.contains("mode=read"))

        #expect(OpenClawMCPSupport.isOperatorOAuthServer(["auth": .string("oauth")]) == true)
        #expect(OpenClawMCPSupport.isOperatorOAuthServer(["auth": .string("oauth"), "enabled": .bool(false)]) == false)
        #expect(OpenClawMCPSupport.isOperatorOAuthServer(["auth": .string("oauth"), "oauth": .object(["identity": .string("per-requester")])]) == false)
        #expect(OpenClawMCPSupport.isOperatorOAuthServer(["auth": .string("oauth"), "oauth": .object(["authProfileId": .string("p1")])]) == false)

        // Re-enable writes null (canonical enabled-by-default)
        let enablePatch = OpenClawMCPSupport.toggleServerPatch(name: "linear", enabled: true)
        #expect(enablePatch["mcp"]?["servers"]?["linear"]?["enabled"] == .null)
        let disablePatch = OpenClawMCPSupport.toggleServerPatch(name: "linear", enabled: false)
        #expect(disablePatch["mcp"]?["servers"]?["linear"]?["enabled"] == .bool(false))

        // Remove server computes replacePaths for array children
        let rp = OpenClawMCPSupport.removeServerReplacePaths(name: "stdio1", existingObj: ["command": .string("npx"), "args": .array([.string("-y")])])
        #expect(rp.contains("mcp.servers.stdio1"))
        #expect(rp.contains("mcp.servers.stdio1.args"))

        // Standalone MCP App URL strips fragment ticket in display URL
        let appURL = URL(string: "https://gw.example.com/mcp-app/standalone/view1#secret-ticket-xyz")!
        let cleanApp = OpenClawWebSurfacePolicy.sanitizedDisplayURL(appURL)
        #expect(!cleanApp.absoluteString.contains("secret-ticket-xyz"))
    }

    @Test("Channels support distinguishes senderId from senderLabel, honors notifySupported & bootstrapCommandOwner, and builds safe WhatsApp QR params")
    func channelsSupportContracts() {
        let snap = OpenClawChannelsSupport.parsePairingSnapshot(.object([
            "commandOwnerConfigured": .bool(false),
            "limits": .object(["pendingPerAccount": .number(5), "ttlMs": .number(600_000)]),
            "requests": .array([
                .object([
                    "requestId": .string("req-1"),
                    "channel": .string("telegram"),
                    "channelLabel": .string("Telegram"),
                    "accountId": .string("default"),
                    "accountLabel": .string("Main Bot"),
                    "senderId": .string("987654321"),
                    "senderLabel": .string("telegramUserId"),
                    "notifySupported": .bool(false),
                    "metadata": .object(["username": .string("@otto")]),
                ]),
            ]),
        ]))
        #expect(snap.commandOwnerConfigured == false)
        #expect(snap.pendingLimit == 5)
        #expect(snap.requests.count == 1)
        #expect(snap.requests[0].senderId == "987654321")
        #expect(snap.requests[0].senderLabel == "telegramUserId")
        #expect(snap.requests[0].notifySupported == false)
        #expect(snap.requests[0].metadata["username"] == "@otto")

        // When notifySupported == false, buildPairingApproveParams omits `notify`
        let approveParams = OpenClawChannelsSupport.buildPairingApproveParams(
            request: snap.requests[0], notify: true, bootstrapCommandOwner: true
        )
        #expect(approveParams["notify"] == nil)
        #expect(approveParams["bootstrapCommandOwner"]?.bool == true)

        // WhatsApp start uses force: linked (false on first link, true on relink)
        let firstLink = OpenClawChannelsSupport.buildWhatsAppStartParams(accountId: "default", linked: false)
        #expect(firstLink["force"]?.bool == false)
        let relink = OpenClawChannelsSupport.buildWhatsAppStartParams(accountId: "default", linked: true)
        #expect(relink["force"]?.bool == true)

        let wait = OpenClawChannelsSupport.buildWhatsAppWaitParams(
            accountId: "default", sessionKey: "sess-1", currentQrDataUrl: "data:image/png;base64,AAAA", timeoutMs: 120_000
        )
        #expect(wait["sessionKey"]?.string == "sess-1")
        #expect(wait["currentQrDataUrl"]?.string == "data:image/png;base64,AAAA")
        #expect(wait["timeoutMs"]?.int == 120_000)
    }
}
