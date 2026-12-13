// Phone Calls (Beta) › Setup & how to use: plain-language guide covering samplehost setup, how to place and steer calls
// from a chat, Voice API vs. TeXML connections, and samplehost account verification tiers.

import SwiftUI
import UIKit

struct PhoneGuideView: View {

    var body: some View {
        Form {
            Section {
                guideStep(
                    number: "1",
                    title: "Add credit & get a samplehost number",
                    detail: "Open the samplehost portal, check your available credit under Billing and get an active voice number under Numbers › Buy Numbers."
                )
                guideStep(
                    number: "2",
                    title: "Connect your samplehost API key",
                    detail: "Create an API key under Keys & Credentials › API Keys and paste it into Settings › Voice & Calls › Phone Calls (Beta). Your key stays in this device's Keychain and is never sent to your gateway."
                )
                guideStep(
                    number: "3",
                    title: "Create your Voice API connection & AI Assistant",
                    detail: "Choose your number, a Voice API connection and an assistant, then save. If you need a connection or assistant, HQ can create them here. Linking the number can change incoming call routing."
                )
                guideStep(
                    number: "4",
                    title: "Run Check my setup",
                    detail: "Check My Setup reads your samplehost account without placing a call. Use Refresh from samplehost after making changes in the portal."
                )
                Link(destination: URL(string: "https://portal.samplehost.invalid/")!) {
                    Label("Open samplehost Portal", systemImage: "arrow.up.right.square")
                }
            } header: {
                Text("Quick Setup")
            }

            Section {
                guideRow(
                    symbol: "sparkles",
                    title: "Ask your bot in any chat",
                    detail: "Ask in plain words — for example, “Call Corner Bistro at 212 555 0142 to book a table for two at 7” or “Call me to plan my afternoon.” Your bot prepares a Call card with the goal and opening line. Nothing dials until you tap Review and Place call."
                )
                guideRow(
                    symbol: "phone.fill",
                    title: "Start a Call Manually",
                    detail: "In a chat, choose ⋯ › Phone Call. Enter the number and purpose, then review the opening line, recording and sharing before placing the call. samplehost bills your calls."
                )
                guideRow(
                    symbol: "bubble.left.and.exclamationmark.bubble.right.fill",
                    title: "Follow & steer live",
                    detail: "Keep HQ open to see questions and send instructions. The transcript arrives in batches and can lag. Closing the call screen leaves the call running. Tap the call notice in chat to return."
                )
                guideRow(
                    symbol: "text.Append",
                    symbolFallback: "doc.text",
                    title: "Automatic Chat Summary",
                    detail: "If sharing is on, HQ sends the outcome, answers and transcript to the original chat. If that chat is closed, the result waits until you open it. Manage this in Phone Calls settings."
                )
            } header: {
                Text("How to use Phone Calls")
            }

            Section {
                VStack(alignment: .leading, spacing: dp(6)) {
                    Text("Use Voice API (Call Control), not TeXML")
                        .font(Font.hq(.subheadline, weight: .semibold))
                    Text("Choose a Voice API application with an HTTPS webhook and an enabled outbound profile. The TeXML application samplehost creates for an assistant can’t place these outbound calls.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                    Text("If the portal needs a webhook, use the no-server address below when accepted. Only enter a live address you control. samplehost sends call details there.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
                .padding(.vertical, dp(2))

                Button {
                    UIPasteboard.general.string = PhoneLimits.voiceWebhookURL
                    Haptics.play(.success)
                    HQToast.copied()   // [toast] the one "Copied"
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: dp(2)) {
                            Text("Copy no-server webhook URL")
                            Text(PhoneLimits.voiceWebhookURL)
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                        }
                        Spacer()
                        Image(systemName: "doc.on.doc")
                            .foregroundStyle(Color.hqTintText)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("phone.guide.copy-webhook")
            } header: {
                Text("Voice Connection Troubleshooting")
            } footer: {
                Text("HQ reads call status, events, and transcripts directly from samplehost with your API key, so no webhook server is needed.")
            }

            Section {
                VStack(alignment: .leading, spacing: dp(6)) {
                    Text("If you can only call verified numbers")
                        .font(Font.hq(.subheadline, weight: .semibold))
                    Text("Check your account verification, available credit and the destination countries allowed by your outbound voice profile. Your number’s country may differ from the country you’re calling.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
                .padding(.vertical, dp(2))
            } header: {
                Text("Calling Outside Your Own Number")
            }
        }
        .hqGroupedPage()
        .accessibilityIdentifier("phone.guide")
    }

    private func guideStep(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
            Text(number)
                .font(Font.hq(.subheadline, weight: .bold))
                .foregroundStyle(Color.hqTintText)
                .frame(minWidth: dp(18), alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                Text(detail)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .padding(.vertical, dp(2))
        .accessibilityElement(children: .combine)
    }

    private func guideRow(symbol: String, symbolFallback: String? = nil, title: String, detail: String) -> some View {
        let resolvedSymbol = UIImage(systemName: symbol) != nil ? symbol : (symbolFallback ?? "phone")
        return HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
            Image(systemName: resolvedSymbol)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqTintText)
                .frame(minWidth: dp(20))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                Text(detail)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .padding(.vertical, dp(2))
        .accessibilityElement(children: .combine)
    }
}
