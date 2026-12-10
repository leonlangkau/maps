import RadarKit
import SwiftUI

/// Every setting, organised by what a driver cares about rather than by data
/// model.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private func alerts<T>(_ path: WritableKeyPath<AlertSettings, T>) -> Binding<T> {
        Binding(
            get: { model.alertSettings[keyPath: path] },
            set: { value in
                var next = model.alertSettings
                next[keyPath: path] = value
                model.update(alerts: next)
            }
        )
    }

    private func prefs<T>(_ path: WritableKeyPath<AppPreferences, T>) -> Binding<T> {
        Binding(
            get: { model.prefs[keyPath: path] },
            set: { value in
                var next = model.prefs
                next[keyPath: path] = value
                model.update(prefs: next)
            }
        )
    }

    private func avoid(_ avoid: Avoid) -> Binding<Bool> {
        Binding(
            get: { model.fuelSettings.avoid.contains(avoid) },
            set: { model.setAvoid(avoid, $0) }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                voice
                warnings
                map
                routes
                places
                server
                tryItOut
                about
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Sections

    private var voice: some View {
        Section {
            Toggle("Spoken warnings", isOn: Binding(
                get: { !model.alertSettings.muted },
                set: { on in
                    var next = model.alertSettings
                    next.muted = !on
                    model.update(alerts: next)
                }
            ))
            Toggle("Spoken directions", isOn: prefs(\.voiceGuidance))
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill")
                    .foregroundStyle(.secondary)
                Slider(value: prefs(\.voiceVolume), in: 0.2...1)
                    .accessibilityLabel("Voice volume")
                Image(systemName: "speaker.wave.3.fill")
                    .foregroundStyle(.secondary)
            }
            Button {
                model.testVoice()
            } label: {
                Label("Hear the voice", systemImage: "play.circle")
            }
        } header: {
            Text("Voice")
        } footer: {
            Text("Music dips while Radar AU speaks, and podcasts pause. Turning spoken warnings off keeps the banners and the screen flash.")
        }
    }

    private var warnings: some View {
        Section {
            Toggle("Flash the screen", isOn: alerts(\.flashEnabled))
            LabelledSlider(
                title: "Extra warning on my own road",
                value: alerts(\.sameRoadLeadMultiplier),
                range: 1...2.5,
                format: { "\(Int(($0 * 100).rounded()))%" }
            )
            LabelledSlider(
                title: "Stay quiet below",
                value: alerts(\.minSpeedKmh),
                range: 0...60,
                format: { $0 < 1 ? "Off" : "\(Int($0.rounded())) km/h" }
            )
            NavigationLink("Each kind of warning") {
                KindSettingsView()
            }
        } header: {
            Text("Warnings")
        } footer: {
            Text("Something on the road you're on is called out earlier than something that is just nearby.")
        }
    }

    private var map: some View {
        Section("Map") {
            Picker("Appearance", selection: prefs(\.appearance)) {
                ForEach(Appearance.allCases) { appearance in
                    Text(appearance.label).tag(appearance)
                }
            }
            Picker("Map style", selection: prefs(\.mapKind)) {
                ForEach(MapKind.allCases) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            Toggle("Live traffic", isOn: prefs(\.showsTraffic))
            Toggle("3D driving view", isOn: prefs(\.drivingView3D))
            Toggle("Show cameras on the map", isOn: prefs(\.showCamerasOnMap))
            Toggle("Keep the screen on", isOn: prefs(\.keepScreenOn))
        }
    }

    private var routes: some View {
        Section {
            Toggle("Avoid tolls", isOn: avoid(.tolls))
            Toggle("Avoid motorways", isOn: avoid(.motorways))
            NavigationLink {
                FuelFiltersView()
            } label: {
                LabeledContent("Fuel", value: fuelSummary)
            }
        } header: {
            Text("Routes and fuel")
        }
    }

    private var fuelSummary: String {
        let s = model.fuelSettings
        return "\(s.fuel.label) · up to \(FuelChoices.detourLabel(s.maxDetourKm)) off route"
    }

    private var places: some View {
        Section("Places") {
            NavigationLink {
                PlacesSettingsView()
            } label: {
                LabeledContent(
                    "Saved and recent",
                    value: "\(model.places.saved.count) saved"
                )
            }
        }
    }

    private var server: some View {
        Section {
            NavigationLink {
                ServerSettingsView()
            } label: {
                LabeledContent("Radar AU server", value: serverStatus)
            }
            LabeledContent("Cameras on this phone", value: "\(model.cameras.count)")
            if model.hasServer {
                LabeledContent("Live hazards nearby", value: "\(model.hazards.count)")
                Button("Update cameras now") { model.syncCamerasNow() }
            }
        } header: {
            Text("Data")
        } footer: {
            Text("Cameras are stored on the phone, so they keep working without signal. Live hazards, reports and fuel prices need the server.")
        }
    }

    private var serverStatus: String {
        guard model.hasServer else { return "Not set up" }
        switch model.serverReachable {
        case true?: return "Connected"
        case false?: return "Offline"
        case nil: return "Checking…"
        }
    }

    private var tryItOut: some View {
        Section {
            Button {
                model.simulateDrive()
            } label: {
                Label(
                    model.mode == .driving ? "Simulate a drive to the airport" : "Simulate driving this route",
                    systemImage: "car.fill"
                )
            }
            if model.isSimulating {
                Button {
                    model.stopSimulation()
                } label: {
                    Label("Stop the simulation", systemImage: "stop.fill")
                }
            }
            Button {
                model.plantTestCamera()
                dismiss()
            } label: {
                Label("Place a test camera 600 m ahead", systemImage: "camera.badge.ellipsis")
            }
            if !model.testThreats.isEmpty {
                Button(role: .destructive) {
                    model.clearTestThreats()
                } label: {
                    Label("Remove test warnings", systemImage: "trash")
                }
            }
        } header: {
            Text("Try it out")
        } footer: {
            Text("A pretend car drives the route with a camera, a police report and roadworks on the way, so you can see and hear everything without leaving the couch.")
        }
    }

    private var about: some View {
        Section {
            LabeledContent("Version", value: Self.version)
            Text("Camera locations come from state government open data. Live hazards come from the road authorities and from other drivers. Fuel prices come from the state fuel price schemes. Maps, search and directions are Apple's.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Radar AU never detects or interferes with any enforcement equipment. Drive to the conditions and the posted limit.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("About")
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
}

// MARK: - Per-kind warnings

struct KindSettingsView: View {
    @Environment(AppModel.self) private var model

    private struct Entry: Identifiable {
        let kind: String
        let title: String
        var id: String { kind }
    }

    private struct KindGroup: Identifiable {
        let name: String
        var entries: [Entry]
        var id: String { name }
    }

    /// The kinds in the order Settings shows them, grouped under headings.
    private static let groups: [KindGroup] = {
        var groups: [KindGroup] = []
        for item in AlertSettings.editableKinds {
            let entry = Entry(kind: item.kind, title: item.title)
            if let last = groups.indices.last, groups[last].name == item.group {
                groups[last].entries.append(entry)
            } else {
                groups.append(KindGroup(name: item.group, entries: [entry]))
            }
        }
        return groups
    }()

    var body: some View {
        Form {
            ForEach(Self.groups) { group in
                Section(group.name) {
                    ForEach(group.entries) { entry in
                        KindEditor(
                            title: entry.title,
                            kind: model.alertSettings.forKind(entry.kind)
                        ) { updated in
                            var next = model.alertSettings
                            next.kinds[entry.kind] = updated
                            model.update(alerts: next)
                        }
                    }
                }
            }
            Section {
                Button("Back to the defaults") {
                    var next = model.alertSettings
                    next.kinds = AlertSettings.defaultKinds
                    model.update(alerts: next)
                }
            }
        }
        .navigationTitle("Each kind of warning")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One kind of warning: do I want it, how loud, and how early.
private struct KindEditor: View {
    let title: String
    let kind: KindSettings
    let onChange: (KindSettings) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(title, isOn: Binding(
                get: { kind.enabled },
                set: { var next = kind; next.enabled = $0; onChange(next) }
            ))
            .font(.body.weight(.medium))

            if kind.enabled {
                HStack(spacing: 8) {
                    OptionChip(title: "Voice", systemImage: "speaker.wave.2.fill", isOn: kind.voice) {
                        var next = kind
                        next.voice.toggle()
                        onChange(next)
                    }
                    OptionChip(title: "Flash", systemImage: "bolt.fill", isOn: kind.flash) {
                        var next = kind
                        next.flash.toggle()
                        onChange(next)
                    }
                }
                LabelledSlider(
                    title: "Warn me",
                    value: Binding(
                        get: { kind.leadSeconds },
                        set: { var next = kind; next.leadSeconds = $0; onChange(next) }
                    ),
                    range: 5...90,
                    format: { "\(Int($0.rounded())) s ahead" }
                )
                LabelledSlider(
                    title: "Or anywhere within",
                    value: Binding(
                        get: { kind.radiusM },
                        set: { var next = kind; next.radiusM = $0; onChange(next) }
                    ),
                    range: 100...1500,
                    format: { "\(Int(($0 / 50).rounded()) * 50) m" }
                )
            }
        }
        .padding(.vertical, 4)
    }
}

private struct OptionChip: View {
    let title: String
    let systemImage: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            FilterChip(text: title, systemImage: systemImage, selected: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct LabelledSlider: View {
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(format(value.wrappedValue))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            Slider(value: value, in: range)
                .accessibilityLabel(title)
                .accessibilityValue(format(value.wrappedValue))
        }
    }
}

// MARK: - Places

struct PlacesSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                if model.places.saved.isEmpty {
                    Text("Tap the star on a destination to save it.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.places.saved) { place in
                    PlaceLine(place: place)
                }
                .onDelete { offsets in
                    let doomed = offsets.map { model.places.saved[$0] }
                    doomed.forEach { model.toggleSaved($0) }
                }
            } header: {
                Text("Saved")
            }
            Section {
                if model.places.recents.isEmpty {
                    Text("Nowhere yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.places.recents) { place in
                    PlaceLine(place: place)
                }
                .onDelete { offsets in
                    let doomed = offsets.map { model.places.recents[$0] }
                    doomed.forEach { model.removeRecent($0) }
                }
                if !model.places.recents.isEmpty {
                    Button("Clear recent places", role: .destructive) {
                        model.clearRecents()
                    }
                }
            } header: {
                Text("Recent")
            }
        }
        .navigationTitle("Places")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PlaceLine: View {
    let place: Place

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(place.name)
            if let subtitle = place.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Server

struct ServerSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var token = ""
    @State private var loaded = false

    private var candidate: BackendConfig { BackendConfig(baseUrl: url, appToken: token) }

    var body: some View {
        Form {
            Section {
                TextField("https://radar-au.you.workers.dev", text: $url)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("App token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Address and token")
            } footer: {
                Text("The address of your Cloudflare Worker and the APP_TOKEN secret you gave it. Both stay on this phone.")
            }

            Section {
                Button("Save") {
                    model.update(backend: candidate)
                    dismiss()
                }
                .disabled(!candidate.isUsable || candidate == model.backend)

                if Backend.bundled.isUsable, model.backend != Backend.bundled {
                    Button("Use the server built into the app") {
                        model.update(backend: Backend.bundled)
                        dismiss()
                    }
                }
                if model.hasServer {
                    Button("Disconnect", role: .destructive) {
                        model.update(backend: BackendConfig(baseUrl: "", appToken: ""))
                        url = ""
                        token = ""
                    }
                }
            } footer: {
                if !url.isEmpty, !candidate.isUsable {
                    Text("That needs a full address starting with https:// and a token.")
                }
            }
        }
        .navigationTitle("Radar AU server")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            url = model.backend.baseUrl
            token = model.backend.appToken
        }
    }
}
