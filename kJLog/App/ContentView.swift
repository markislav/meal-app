//
//  ContentView.swift
//  kJLog — App
//
//  Root navigation: a dark-mode tab bar that makes every Sprint 2 screen
//  reachable from launch. Each tab owns its own NavigationStack.
//

import SwiftData
import SwiftUI

struct ContentView: View {
    let health: any HealthDataProviding

    enum RootTab: Hashable {
        case ledger
        case batchLab
        case takeaway
    }

    @State private var selection: RootTab = .ledger

    var body: some View {
        TabView(selection: $selection) {
            Tab("Ledger", systemImage: "chart.pie", value: RootTab.ledger) {
                LedgerView(health: health)
            }

            Tab("Batch Lab", systemImage: "scalemass", value: RootTab.batchLab) {
                BatchLabView()
            }

            Tab("Takeaway", systemImage: "takeoutbag.and.cup.and.straw", value: RootTab.takeaway) {
                // Back to the ledger once the order is logged, so the new total shows.
                TakeawayDeconstructorView(onLogged: { _ in selection = .ledger })
            }
        }
        .preferredColorScheme(.dark)
    }
}

#if DEBUG
#Preview("Root tabs") {
    ContentView(health: MockHealthKitManager.preview)
        .modelContainer(PreviewSampleData.makeContainer())
}
#endif
