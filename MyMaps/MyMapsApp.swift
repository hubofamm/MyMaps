import SwiftUI

@main
struct MyMapsApp: App {
    @StateObject private var link: BoardLink
    @StateObject private var nav: Navigator
    @Environment(\.scenePhase) private var phase
    @State private var showLaunch = true

    init() {
        // made right away (also when iOS wakes MyMaps in the background for the dash, e.g. to check a call)
        let l = BoardLink()
        let n = Navigator(link: l)
        _link = StateObject(wrappedValue: l)
        _nav = StateObject(wrappedValue: n)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                if showLaunch { LaunchView().transition(.opacity).zIndex(1) }
            }
            .environmentObject(link)
            .environmentObject(nav)
            .preferredColorScheme(.dark)
            .tint(MM.accent)
            .onAppear {
                _ = OfflineStore.shared                    // deletes maps older than 3 days
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { withAnimation(.easeOut(duration: 0.35)) { showLaunch = false } }
            }
            .onChange(of: phase) { p in
                nav.setActive(p == .active)                 // map on the dash while MyMaps is open
                if p == .active { OfflineStore.shared.cleanExpired() }
            }
        }
    }
}
