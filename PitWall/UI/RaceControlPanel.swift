import SwiftUI

/// Race control messages, newest first, as a panel of its own. The list itself is the drawer's
/// first tab (Features/History/RaceControlList.swift); DrawerPanel holds it with the other tabs.
struct RaceControlPanel: View {
    let store: PitwallStore

    var body: some View {
        Panel("Race control", accessory: { RaceControlAccessory(store: store, spread: false) }) {
            RaceControlList(store: store)
        }
    }
}
