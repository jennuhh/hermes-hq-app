// Filter & Sort sheet and Pinned Pages customizer for the OpenClaw sidebar.

import SwiftUI

struct OpenClawFilterSortSheet: View {
    @Bindable var store: OpenClawWorkspaceStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Filters") {
                    Picker("Status", selection: $store.statusFilter) {
                        ForEach(OpenClawSessionStatusFilter.allCases, id: \.self) { status in
                            Text(status.title).tag(status)
                        }
                    }
                    
                    Toggle("Show Automation / Cron Sessions", isOn: $store.showCronSessions)
                }

                Section("Display") {
                    if !store.isTeamMode {
                        Picker("Group by", selection: $store.groupBy) {
                            ForEach(OpenClawSessionGroupBy.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }

                        Picker("Hide empty groups", selection: $store.hideEmptyGroups) {
                            ForEach(OpenClawHideEmptyGroups.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                    }

                    Picker("Sort by", selection: $store.sortBy) {
                        ForEach(OpenClawSessionSortBy.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Toggle("Show message previews", isOn: $store.showMessagePreview)
                }

                if store.hasAnyFilterOrDisplayChanges {
                    Section {
                        Button("Reset to Defaults", role: .destructive) {
                            store.resetFiltersAndDisplay()
                        }
                    }
                }
            }
            .hqGroupedPage()   // [desktoplook] the page follows the skin
            .navigationTitle("Filter & Sort")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct OpenClawPinPagesSheet: View {
    @Bindable var store: OpenClawWorkspaceStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Pinned Pages") {
                    ForEach(store.pinnedPages) { page in
                        HStack(spacing: 10) {
                            Image(systemName: page.systemImage)
                                .foregroundStyle(Color.hqTint)
                                .frame(width: 22)
                            Text(page.title)
                            Spacer()
                            Button {
                                store.pinnedPages.removeAll { $0 == page }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(Color.hqRed)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onMove { from, to in
                        store.pinnedPages.move(fromOffsets: from, toOffset: to)
                    }
                }

                Section("Available Pages") {
                    let available = OpenClawGatewayPageID.allCases.filter { !store.pinnedPages.contains($0) }
                    ForEach(available) { page in
                        Button {
                            store.pinnedPages.append(page)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: page.systemImage)
                                    .foregroundStyle(Color.hqLabel2)
                                    .frame(width: 22)
                                Text(page.title)
                                    .foregroundStyle(Color.hqLabel)
                                Spacer()
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Color.hqGreen)
                            }
                        }
                    }
                }
            }
            .hqGroupedPage()   // [desktoplook] the page follows the skin
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Edit Pinned Pages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
