// OpenClaw Agents Home (/agents) roster view: working agents first, then most recently active,
// with identity, model, live status, Home preview, and direct "Open Chat" jump.

import SwiftUI
import UIKit

@MainActor
enum OpenClawAgentsRosterScreen {
    static func make(store: OpenClawWorkspaceStore,
                     onOpenAgentHome: @escaping (OpenClawAgentSummary) -> Void,
                     onNewAgent: @escaping () -> Void) -> UIViewController {
        let controller = UIHostingController(rootView: OpenClawAgentsRosterView(
            store: store,
            onOpenAgentHome: onOpenAgentHome,
            onNewAgent: onNewAgent
        ))
        controller.title = "Agents"
        return controller
    }
}

struct OpenClawAgentsRosterView: View {
    @Bindable var store: OpenClawWorkspaceStore
    let onOpenAgentHome: (OpenClawAgentSummary) -> Void
    let onNewAgent: () -> Void

    private var sortedAgents: [OpenClawAgentSummary] {
        store.agents.sorted { lhs, rhs in
            if lhs.isWorking != rhs.isWorking { return lhs.isWorking }
            return (lhs.lastActive ?? 0) > (rhs.lastActive ?? 0)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(sortedAgents) { agent in
                    agentCard(agent)
                }
            }
            .padding(16)
        }
        .background(Color.hqPage)
        .navigationTitle("Agents")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onNewAgent()
                } label: {
                    Label("New Agent", systemImage: "person.badge.plus")
                }
            }
        }
        .refreshable {
            await store.refresh()
        }
    }

    private func agentCard(_ agent: OpenClawAgentSummary) -> some View {
        let isActive = agent.id == store.activeAgentId
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                OpenClawAgentAvatarBadge(agent: agent, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.displayName)
                            .font(Font.hq(.headline))
                        if agent.isDefault {
                            Text("Default")
                                .font(Font.hq(.caption2).weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.hqTint.opacity(0.12), in: Capsule())
                                .foregroundStyle(Color.hqTint)
                        }
                        if isActive {
                            Text("Active")
                                .font(Font.hq(.caption2).weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.18), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    if let model = agent.model, !model.isEmpty {
                        Text(model)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                Spacer()
                if agent.isWorking {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Working")
                            .font(Font.hq(.caption2).weight(.medium))
                            .foregroundStyle(Color.hqLabel2)
                    }
                } else if let ts = agent.lastActive {
                    Text(Date(timeIntervalSince1970: ts).formatted(.relative(presentation: .named)))
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel3)
                }
            }

            if let preview = agent.homePreview, !preview.isEmpty {
                Text(preview)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
            }

            HStack {
                Button {
                    store.activeAgentId = agent.id
                    onOpenAgentHome(agent)
                } label: {
                    Label("Open Home Chat", systemImage: "bubble.left.fill")
                        .font(Font.hq(.subheadline).weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Spacer()

                if agent.unreadCount > 0 {
                    Text("\(agent.unreadCount) unread")
                        .font(Font.hq(.caption).weight(.semibold))
                        .foregroundStyle(Color.hqTint)
                }
            }
        }
        .padding(14)
        .background(Color.hqGroupedCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
