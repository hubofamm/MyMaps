import SwiftUI

@main
struct MyMapsApp: App {
    @StateObject private var link: BoardLink
    @StateObject private var nav: Navigator
    @Environment(\.scenePhase) private var phase

    init() {
        // made right away (also when iOS wakes MyMaps in the background for the dash, e.g. to check a call)
        let l = BoardLink()
        let n = Navigator(link: l)
        _link = StateObject(wrappedValue: l)
        _nav = StateObject(wrappedValue: n)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(link)
                .environmentObject(nav)
                .preferredColorScheme(.dark)
                .onChange(of: phase) { p in nav.setActive(p == .active) }   // map on the dash while MyMaps is open
        }
    }
}
