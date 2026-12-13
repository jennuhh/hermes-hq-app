// [manual-order] Group By Project's and Group By Bot's Reorder page (Filter › Group By › Reorder Projects…, or a header's
// hold menu): each group has a drag handle. A project's star makes it a Favorite, which keeps it above the rest.
// A move takes effect on the list at once.

import SwiftUI
import UIKit

struct SessionGroupOrderPage: View {
    struct Item: Hashable, Identifiable {
        var key: String
        var title: String
        var canDelete = false
        var look = ProjectLook()
        var isHome = false
        var id: String { key }
    }

    /// Projects (with stars) or bots.
    var bots: Bool
    @State var items: [Item]
    @State var favorites: Set<String>
    /// A hand-picked order is in place (Use Default Order shows).
    @State var custom: Bool
    var onOrder: ([String]) -> Void
    var onFavorite: (String, Bool) -> Void
    /// Drops the hand-picked order; returns the groups in the default order.
    var onDefault: () -> [Item]
    var onDelete: (Item) -> Void

    private var favoriteItems: [Item] { items.filter { favorites.contains($0.key) } }
    private var otherItems: [Item] { items.filter { !favorites.contains($0.key) } }

    var body: some View {
        List { Group {
            if !bots, !favoriteItems.isEmpty {
                Section {
                    rows(favoriteItems, favorite: true)
                } header: { HQSectionLabel { Text("Favorites") } }
            }
            Section {
                rows(bots ? items : otherItems, favorite: false)
            } header: {
                if !bots, !favoriteItems.isEmpty { HQSectionLabel { Text("Projects") } }
            } footer: { HQSectionFooter {
                Text(bots ? "Drag a bot by its handle to move its chats’ group."
                          : "Drag a project by its handle to move it. A starred project is a Favorite and stays on top.")
            } }
            if custom {
                Section {
                    Button("Use Default Order") {
                        Haptics.play(.selection)
                        custom = false
                        items = onDefault()
                    }
                    .accessibilityIdentifier("group-order.default")
                } footer: { HQSectionFooter {
                    Text(bots ? "The bot with the newest chat first." : "The project with the newest chat first, Home last. Favorites stay on top.")
                } }
            }
        }.hqMacSettingsRowInsets() }
        .settingsList()
        .environment(\.editMode, .constant(DeviceWord.isMac ? .inactive : .active))
    }

    @ViewBuilder
    private func rows(_ lane: [Item], favorite: Bool) -> some View {
        ForEach(lane) { item in
            HStack(spacing: dp(12)) {
                if !bots {
                    Group {
                        if item.isHome {
                            Image(systemName: "house")
                                .font(Font.hqSystem(size: HQFont.scaled(15), weight: .medium))
                                .foregroundStyle(Color.hqLabel2)
                        } else {
                            ProjectLookMark(look: item.look, size: 17, defaultFilled: false)
                        }
                    }
                    .frame(width: HQFont.scaled(24))
                    .accessibilityHidden(true)
                }
                Text(item.title).foregroundStyle(Color.hqLabel).lineLimit(2)
                Spacer(minLength: 0)
                if !bots {
                    if item.canDelete {
                        Button { onDelete(item) } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(Color.red)
                                .frame(minWidth: dp(44), minHeight: dp(44))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(item.title)")
                    }
                    Button {
                        Haptics.play(.selection)
                        let on = !favorites.contains(item.key)
                        if on { favorites.insert(item.key) } else { favorites.remove(item.key) }
                        onFavorite(item.key, on)
                    } label: {
                        Image(systemName: favorite ? "star.fill" : "star")
                            .foregroundStyle(favorite ? Color.hqTintText : Color.hqLabel3)
                            .frame(minWidth: dp(44), minHeight: dp(44))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(favorite ? "Remove \(item.title) from Favorites" : "Add \(item.title) to Favorites")
                    .accessibilityIdentifier("group-order.star.\(item.title)")
                }
                #if targetEnvironment(macCatalyst)
                Image(systemName: "line.3.horizontal")
                    .font(Font.hqSystem(size: HQFont.scaled(16), weight: .medium))
                    .foregroundStyle(Color.hqLabel3)
                    .frame(width: dp(36), height: dp(36))
                    .overlay { MacGroupOrderHandle() }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Reorder \(item.title)")
                    .accessibilityActions {
                        if let index = lane.firstIndex(of: item) {
                            if index > 0 {
                                Button("Move Up") { move(lane, from: IndexSet(integer: index), to: index - 1) }
                            }
                            if index + 1 < lane.count {
                                Button("Move Down") { move(lane, from: IndexSet(integer: index), to: index + 2) }
                            }
                        }
                    }
                #endif
            }
            .accessibilityIdentifier("group-order.\(item.title)")
        }
        .onMove { from, to in move(lane, from: from, to: to) }
    }

    /// A move inside one lane (the favorites, or the rest), written back over the whole order.
    private func move(_ lane: [Item], from: IndexSet, to: Int) {
        var moved = lane
        moved.move(fromOffsets: from, toOffset: to)
        guard moved != lane else { return }
        let laneKeys = Set(lane.map(\.key))
        var rest = moved.makeIterator()
        items = items.map { laneKeys.contains($0.key) ? (rest.next() ?? $0) : $0 }
        Haptics.play(.selection)
        custom = true
        onOrder(items.map(\.key))
    }
}

#if targetEnvironment(macCatalyst)
/// In a Catalyst sheet the edit-mode handle can start a system drag that never reaches onMove.
/// Track the mouse in the list itself so UIKit handles the lift, scrolling and drop. SwiftUI
/// still owns the section boundaries and the onMove callback.
private struct MacGroupOrderHandle: UIViewRepresentable {
    func makeUIView(context: Context) -> Handle { Handle() }
    func updateUIView(_ view: Handle, context: Context) {}

    final class Handle: UIControl {
        private weak var list: UICollectionView?

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            var ancestor = superview
            while let view = ancestor, !(view is UICollectionView) { ancestor = view.superview }
            guard let list = ancestor as? UICollectionView,
                  let index = list.indexPathForItem(at: touch.location(in: list)),
                  list.beginInteractiveMovementForItem(at: index) else { return false }
            self.list = list
            return true
        }

        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard let list else { return false }
            list.updateInteractiveMovementTargetPosition(touch.location(in: list))
            return true
        }

        override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
            list?.endInteractiveMovement()
            list = nil
        }

        override func cancelTracking(with event: UIEvent?) {
            list?.cancelInteractiveMovement()
            list = nil
        }
    }
}
#endif

extension SessionGroupOrderPage {
    /// The page in a sheet (✕ on the phone, Done on the Mac).
    @MainActor static func sheet(bots: Bool, items: [Item], favorites: Set<String>, custom: Bool,
                                 onOrder: @escaping ([String]) -> Void, onFavorite: @escaping (String, Bool) -> Void,
                                 onDefault: @escaping () -> [Item], onDelete: @escaping (Item) -> Void) -> UINavigationController {
        let page = SessionGroupOrderPage(bots: bots, items: items, favorites: favorites, custom: custom,
                                         onOrder: onOrder, onFavorite: onFavorite, onDefault: onDefault, onDelete: onDelete)
        return ChatSheet.wrap(UIHostingController(rootView: page), title: bots ? "Reorder Bots" : "Reorder Projects",
                              detents: [.large()])
    }
}
