import SwiftUI

@main
struct MurmurApp: App {
    @StateObject private var link = Link()
    var body: some Scene {
        WindowGroup {
            TabView {
                LiveView().tabItem { Label("Live", systemImage: "waveform") }
                MemoryView().tabItem { Label("Memory", systemImage: "book.closed") }
                SettingsView().tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
            }
            .environmentObject(link)
            .tint(.amber)
        }
    }
}

extension Color { static let amber = Color(red: 0.95, green: 0.72, blue: 0.29) }

struct Problem: View {
    @EnvironmentObject var link: Link
    var body: some View {
        if !link.problem.isEmpty { Text(link.problem).font(.subheadline).foregroundStyle(.red) }
    }
}

struct LiveView: View {
    @EnvironmentObject var link: Link
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Murmur").font(.headline)
                Spacer()
                Circle().fill(link.talking ? Color.amber : .secondary.opacity(0.4)).frame(width: 9, height: 9)
                Text(link.status).font(.subheadline).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Problem()
                    Text(link.said).font(.title.weight(.semibold))
                    Text(link.why).font(.subheadline).foregroundStyle(.secondary)
                    Divider().padding(.vertical, 8)
                    ForEach(link.notes) { n in
                        Text(n.text).foregroundStyle(n.mine ? Color.amber : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 20)
            }
            if link.on { Text(link.route).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8) }
            Button {
                if link.on { link.stop() } else { Task { await link.start() } }
            } label: {
                Text(link.on ? "Stop listening" : "Start listening").fontWeight(.semibold)
                    .foregroundStyle(link.on ? Color.primary : .black)
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.borderedProminent)
            .tint(link.on ? Color(white: 0.2) : .amber)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }
}

struct MemoryView: View {
    @EnvironmentObject var link: Link
    @State private var text = ""
    @State private var asking = false
    var body: some View {
        NavigationStack {
            List {
                Problem()
                Section("Tell it something to remember") {
                    TextField("My sister Ana is vegetarian", text: $text).onSubmit(save)
                    Button("Save", action: save).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section("What it remembers") {
                    if link.facts.isEmpty {
                        Text("Nothing yet. It picks up names, plans and preferences by itself, a few seconds after a conversation goes quiet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(link.facts) { f in
                        Text(f.text).swipeActions {
                            Button("Forget", role: .destructive) { Task { await link.forget(f) } }
                        }
                    }
                }
                Section {
                    Button("Delete conversation text", role: .destructive) { asking = true }.disabled(link.kept == 0)
                } footer: {
                    Text("\(link.kept) phrases kept as text for up to 30 days. Sound is never saved. Swipe a memory left to forget it.")
                }
            }
            .navigationTitle("Memory")
            .task { await link.loadMemory() }
            .refreshable { await link.loadMemory() }
            .confirmationDialog("Delete the text of all conversations? What it remembers stays.", isPresented: $asking, titleVisibility: .visible) {
                Button("Delete conversation text", role: .destructive) { Task { await link.forgetConversations() } }
            }
        }
    }
    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        text = ""
        Task { await link.remember(t) }
    }
}

struct SettingsView: View {
    @EnvironmentObject var link: Link
    private func title(_ v: String) -> String {
        let kinds = ["af": "American, female", "am": "American, male", "bf": "British, female", "bm": "British, male"]
        return "\(v.dropFirst(3).capitalized) (\(kinds[String(v.prefix(2))] ?? ""))"
    }
    var body: some View {
        NavigationStack {
            Form {
                Problem()
                Section("How much help") {
                    Picker("Help", selection: $link.level) {
                        Text("Only when needed").tag("low")
                        Text("Often").tag("normal")
                        Text("As much as possible").tag("max")
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                Section("Voice") {
                    Picker("Voice", selection: $link.voice) {
                        ForEach(link.voices.isEmpty ? [link.voice] : link.voices, id: \.self) { Text(title($0)).tag($0) }
                    }
                    Slider(value: $link.speed, in: 0.9...1.5, step: 0.05) { Text("Speaking speed") }
                        minimumValueLabel: { Text("Slow").font(.footnote) } maximumValueLabel: { Text("Fast").font(.footnote) }
                    Button("Test my ear") { link.test() }.disabled(!link.connected)
                }
                Section {
                    Toggle("Use the iPhone's microphone", isOn: $link.phoneMic)
                } footer: {
                    Text("The iPhone hears the people around you. Turn this off to use the AirPods' microphone, for example when the phone is in a bag.")
                }
                Section("Your PC's Tailscale name") {
                    TextField("my-pc.example.ts.net", text: $link.host)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .disabled(link.on)
                }
            }
            .navigationTitle("Settings")
            .task { await link.loadVoices() }
        }
    }
}
