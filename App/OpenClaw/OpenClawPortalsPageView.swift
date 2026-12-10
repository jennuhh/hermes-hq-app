// [openclaw-look] Portals: the list of live previews and, on the page itself, the chosen portal in HQ's signed-in web
// view. The list sits above the preview on a phone and beside it in a wide pane. One layout from the look kit.

// solid-ok: these pages' small sheets draw the look kit's own page (OCPage), in both looks.
import SwiftUI
import UIKit

struct OCPortalsPage: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let wide = sizeClass == .regular
        OCPage(maxWidth: wide ? .infinity : 980) {
            OCSystemsPageLead(title: "Portals", subtitle: "Live previews from agent-run applications.",
                              titled: !model.standalone)
            OCSystemsFamilyHeader(model: model)
            if model.portalsUnsupported {
                OCCard { OCEmpty("This gateway does not support portals.", systemImage: "globe") }
            } else if model.portals.isEmpty {
                emptyHint
            } else if wide {
                HStack(alignment: .top, spacing: dp(20)) {
                    OCPortalsList(model: model).frame(width: dp(270))
                    preview(wide: true)
                }
            } else {
                OCPortalsList(model: model)
                preview(wide: false)
            }
        }
        .refreshable { await model.loadAll() }
        .sheet(isPresented: $model.showingOpenPortal) { OCPortalsOpenSheet(model: model) }
        .confirmationDialog(
            "Close portal \"\(model.confirmClosePortal?.title ?? "")\"?",
            isPresented: Binding(get: { model.confirmClosePortal != nil }, set: { if !$0 { model.confirmClosePortal = nil } }),
            titleVisibility: .visible
        ) {
            if let portal = model.confirmClosePortal {
                Button("Close Portal", role: .destructive) { Task { await model.closePortal(portal) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func preview(wide: Bool) -> some View {
        if let portal = model.selectedPortal {
            OCPortalPreview(model: model, portal: portal, wide: wide)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// With no portals the page is the web page's hint, and the Open portal button so it is not a dead end.
    private var emptyHint: some View {
        OCEmpty("Ask the agent to start a portal:",
                message: "Show me in a portal.\nStart the application in a portal.\nMake the server available in a portal.") {
            Button("Open portal") { model.showingOpenPortal = true }
                .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                .disabled(!model.canWrite)
                .accessibilityIdentifier("openclaw.portals.open")
        }
    }
}

// MARK: - The list

private struct OCPortalsList: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        OCSection("Active portals", count: model.portals.count, trailing: {
            Button {
                model.showingOpenPortal = true
            } label: {
                Label("Open portal", systemImage: "plus")
            }
            .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
            .disabled(!model.canWrite)
            .accessibilityIdentifier("openclaw.portals.open")
        }, content: {
            OCRows {
                ForEach(model.portals) { portal in
                    row(portal)
                }
            }
        })
    }

    private func row(_ portal: OpenClawSystemsSupport.PortalRecord) -> some View {
        let chosen = portal.id == model.selectedPortal?.id
        return Button {
            model.selectedPortalId = portal.id
        } label: {
            HStack(spacing: dp(10)) {
                OCDot(.ok)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(portal.title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel).lineLimit(1)
                    Text(verbatim: "Port \(portal.port)")
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .ocSystemsRowRoom()
            .background {
                // The chosen row: a rounded fill with a margin all round, inside the card.
                if chosen {
                    RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
                        .fill(OCColor.pressed)
                        .padding(dp(4))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(portal.title), port \(portal.port)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .contextMenu {
            if model.canWrite {
                Button("Close portal", systemImage: "xmark.circle", role: .destructive) { model.confirmClosePortal = portal }
            }
        }
    }
}

// MARK: - The preview

/// What the preview area shows for a portal.
private enum OCPortalPreviewState {
    /// The running application, in HQ's signed-in web view.
    case live(URL)
    /// The signed-in account may not open this portal.
    case blocked
}

private struct OCPortalPreview: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var portal: OpenClawSystemsSupport.PortalRecord
    var wide: Bool
    @Environment(\.openURL) private var openURL

    /// Without write access the portal's address carries no token, so the preview could only fail: the lock state
    /// takes its place and the web view is never mounted.
    private var state: OCPortalPreviewState {
        if portal.hasWriteAccess, let raw = portal.authenticatedUrl, let url = URL(string: raw) { return .live(url) }
        return .blocked
    }

    /// The address with its token stripped: the only one shown, copied or handed to the browser.
    private var safeURL: URL? { portal.displayUrl.isEmpty ? nil : URL(string: portal.displayUrl) }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            if wide { head }
            VStack(spacing: 0) {
                bar
                OCDivider()
                surface
                    .frame(maxWidth: .infinity)
                    .frame(height: dp(wide ? 620 : 420))
                    .clipShape(Rectangle())
            }
            .ocCardBack()
        }
    }

    private var facts: String {
        var parts = ["Port " + String(portal.port)]
        if let path = portal.path { parts.append("path \(path)") }
        if let description = portal.description { parts.append(description) }
        return parts.joined(separator: " · ")
    }

    private var head: some View {
        HStack(alignment: .top, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(portal.title).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                OCHint(facts)
            }
            Spacer(minLength: 0)
            if let safeURL {
                Button {
                    openURL(safeURL)
                } label: {
                    Label("Open in new tab", systemImage: "arrow.up.right.square")
                }
                .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
            }
            if model.canWrite {
                Button("Close portal") { model.confirmClosePortal = portal }
                    .ocButton(.danger)
                    .disabled(model.busy)
            }
        }
    }

    /// Reload, the address, and (on a phone, where there is no head) Open in new tab and Close.
    private var bar: some View {
        HStack(spacing: dp(8)) {
            Button {
                model.portalReloadNonce += 1
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .ocButton(.ghost, iconOnly: true)
            .accessibilityLabel("Reload")

            HStack(spacing: dp(6)) {
                Image(systemName: "lock").accessibilityHidden(true)
                Text(verbatim: portal.displayUrl.isEmpty ? "Port " + String(portal.port) : portal.displayUrl)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .font(Font.hqSystem(.caption, design: .monospaced))
            .foregroundStyle(Color.hqLabel2)
            .padding(.horizontal, dp(10))
            .frame(minHeight: dp(30))
            .ocFieldBack()

            if !wide {
                if let safeURL {
                    Button {
                        openURL(safeURL)
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .ocButton(.ghost, iconOnly: true)
                    .accessibilityLabel("Open in new tab")
                }
                if model.canWrite {
                    Button {
                        model.confirmClosePortal = portal
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .ocButton(.ghost, iconOnly: true)
                    .disabled(model.busy)
                    .accessibilityLabel("Close portal")
                }
            }
        }
        .padding(.horizontal, dp(10))
        .padding(.vertical, dp(8))
    }

    @ViewBuilder private var surface: some View {
        switch state {
        case .live(let url):
            OpenClawAuthenticatedWebSurface(
                title: portal.title,
                url: url,
                headers: model.client.openClawHTTPHeaders,
                allowExternalOpen: false
            )
            .id("\(portal.id)-\(model.portalReloadNonce)")
            .accessibilityLabel("\(portal.title) portal preview")
        case .blocked:
            OCEmpty("Write access required", message: "This portal requires an operator with write access.",
                    systemImage: "lock")
                .frame(maxHeight: .infinity)
        }
    }
}

// MARK: - Open portal

/// HQ's own way to open a portal on a port (the web page has none): port, an optional title, a path.
private struct OCPortalsOpenSheet: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        NavigationStack {
            OCPage {
                OCSystemsSheetError(message: model.errorMessage)
                OCCard(spacing: 14) {
                    OCFieldGroup("Port", hint: "The local port the application listens on.") {
                        TextField("3000", text: $model.portalPortDraft)
                            .keyboardType(.numberPad)
                            .ocField(mono: true)
                    }
                    OCFieldGroup("Title (optional)") {
                        TextField("Title", text: $model.portalTitleDraft).ocField()
                    }
                    OCFieldGroup("Path", hint: "Starts with /") {
                        TextField("/", text: $model.portalPathDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .ocField(mono: true)
                    }
                }
            }
            .navigationTitle("Open portal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingOpenPortal = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open") { Task { await model.openNewPortal() } }.disabled(model.busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
