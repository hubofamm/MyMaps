import SwiftUI

/// The dash's 8 settings, the same as on the dash. A change here shows on the dash at once,
/// and a change on the dash shows here.
struct DashSettingsView: View {
    @EnvironmentObject var link: BoardLink
    @Environment(\.dismiss) private var dismiss
    @AppStorage("orsKey") private var key = ""
    @State private var st = DashSettings()
    @State private var editing = false          // a slider is held: don't let dash updates move it
    @State private var confirmForget = false

    private var live: Bool { link.dash != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if !live { notConnected }
                    Group {
                        section("DISPLAY")
                        VStack(spacing: 0) {
                            themeRow
                            divider
                            slider("Brightness", value: $st.brightness, range: 20...100, step: 10, unit: "%")
                            divider
                            segRow("Night mode", ["Auto", "On", "Off"], selection: $st.night)
                            divider
                            slider("Map banner", value: $st.banner, range: 20...100, step: 10, unit: "%")
                        }
                        .padding(.horizontal, 16).card()
                        section("SOUND")
                        slider("Ring volume", value: $st.volume, range: 0...10, step: 1, unit: "", zeroText: "Off")
                            .padding(.horizontal, 16).card()
                        section("CLOCK")
                        segRow("Clock", ["12 H", "24 H"], selection: Binding(get: { st.h24 ? 1 : 0 }, set: { st.h24 = $0 == 1 }))
                            .padding(.horizontal, 16).card()
                        section("MESSAGE TEXT")
                        segRow("Message text", ["Show", "Hide"], selection: Binding(get: { st.preview ? 0 : 1 }, set: { st.preview = $0 == 0 }))
                            .padding(.horizontal, 16).card()
                    }
                    .disabled(!live).opacity(live ? 1 : 0.45)
                    section("IPHONE")
                    Button { confirmForget = true } label: {
                        Text("Forget this iPhone on the dash").font(.system(size: 15, weight: .semibold)).foregroundStyle(MM.danger)
                            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).padding(.horizontal, 16)
                    }
                    .card().disabled(!live).opacity(live ? 1 : 0.45)
                    section("APP")
                    keyCard
                    Text("Map data © OpenStreetMap contributors. Routing and search by openrouteservice.org.")
                        .font(.system(size: 12)).foregroundStyle(MM.dim).padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(MM.ground.ignoresSafeArea())
            .navigationTitle("Dash settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.foregroundStyle(MM.accent) } }
            .confirmationDialog("Forget this iPhone?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { link.forgetOnDash() }
            } message: {
                Text("The dash disconnects. To use it again, pair it from the iPhone Bluetooth settings.")
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { if let d = link.dash { st = d } }
        .onReceive(link.$dash) { d in if let d = d, !editing { st = d } }
        .onChange(of: st) { v in if live && !editing && v != link.dash { link.writeSettings(v) } }
    }

    // MARK: parts

    private var header: some View {
        HStack(spacing: 12) {
            PinLogo().frame(width: 22).frame(width: 40, height: 40).background(RoundedRectangle(cornerRadius: 10).fill(MM.ground))
            VStack(alignment: .leading, spacing: 3) {
                Text("MyMaps Dash").font(MM.brand(14)).foregroundStyle(MM.text)
                Text(live ? "Connected · changes sync both ways" : link.status).font(.system(size: 12)).foregroundStyle(MM.dim)
            }
            Spacer()
        }
        .padding(14).card()
    }

    private var notConnected: some View {
        Text(link.connected ? "Update the dash firmware to change its settings from here."
                            : "Connect the dash to change its settings.")
            .font(.system(size: 13)).foregroundStyle(MM.route).padding(.horizontal, 4)
    }

    private var divider: some View { Rectangle().fill(MM.line).frame(height: 1) }

    private func section(_ t: String) -> some View {
        Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(MM.dim).tracking(0.5)
            .padding(.horizontal, 4).padding(.bottom, -6)
    }

    private var themeRow: some View {
        let looks: [(Color, Color)] = [(Color(red: 44 / 255, green: 50 / 255, blue: 60 / 255), MM.text),
                                       (Color(red: 34 / 255, green: 34 / 255, blue: 36 / 255), MM.text),
                                       (Color(white: 0.96), Color(white: 0.07)),
                                       (Color(white: 0.04), Color(red: 1, green: 0.7, blue: 0.25))]
        return VStack(alignment: .leading, spacing: 10) {
            HStack { Text("Theme"); Spacer(); Text(DashSettings.themes[min(st.theme, 3)]).foregroundStyle(MM.dim) }
                .font(.system(size: 15, weight: .medium)).foregroundStyle(MM.text)
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { i in
                    Button { st.theme = i } label: {
                        VStack(spacing: 5) {
                            Capsule().fill(MM.route).frame(width: 26, height: 5)
                            Text(DashSettings.themes[i]).font(.system(size: 11, weight: .semibold)).foregroundStyle(looks[i].1)
                        }
                        .frame(maxWidth: .infinity).frame(height: 58)
                        .background(RoundedRectangle(cornerRadius: 12).fill(looks[i].0))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(st.theme == i ? MM.accent : MM.line, lineWidth: 2))
                    }
                    .accessibilityLabel(DashSettings.themes[i])
                }
            }
        }
        .padding(.vertical, 14)
    }

    private func slider(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, step: Int, unit: String, zeroText: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).foregroundStyle(MM.text)
                Spacer()
                Text(value.wrappedValue == 0 && zeroText != nil ? zeroText! : "\(value.wrappedValue)\(unit)").foregroundStyle(MM.dim)
            }
            .font(.system(size: 15, weight: .medium))
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step),
                   onEditingChanged: { held in
                       editing = held
                       if !held && live { link.writeSettings(st) }    // send when the finger lifts
                   })
            .tint(MM.accent)
        }
        .padding(.vertical, 14)
    }

    private func segRow(_ title: String, _ labels: [String], selection: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(MM.text)
            HStack(spacing: 4) {
                ForEach(labels.indices, id: \.self) { i in
                    Button { selection.wrappedValue = i } label: {
                        Text(labels[i]).font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(selection.wrappedValue == i ? MM.ground : MM.accent)
                            .frame(maxWidth: .infinity).frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: 9).fill(selection.wrappedValue == i ? MM.accent : Color.clear))
                    }
                }
            }
            .padding(4).background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.165)))
        }
        .padding(.vertical, 14)
    }

    private var keyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Routing key").font(.system(size: 15, weight: .medium)).foregroundStyle(MM.text)
            TextField("", text: $key, prompt: Text("OpenRouteService key").foregroundColor(MM.dim), axis: .vertical)
                .font(.system(.footnote, design: .monospaced)).foregroundStyle(MM.text)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(MM.card2))
            Text(Config.builtInOrsKey.hasPrefix("__") ? "Paste your free key from openrouteservice.org."
                                                       : "A key is built into this app. Paste one here only to replace it.")
                .font(.system(size: 12)).foregroundStyle(MM.dim)
        }
        .padding(16).card()
    }
}
