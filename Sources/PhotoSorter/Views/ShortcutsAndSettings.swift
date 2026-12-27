import SwiftUI

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let sections: [(title: String, rows: [(key: String, desc: String)])] = [
        ("Triage & Layers (Finder Tagged)", [
            ("A  /  1", "Keep (Green tag) & advance"),
            ("2", "Shortlist (Blue tag) & advance"),
            ("3", "Hero (Purple tag) & advance"),
            ("S", "Maybe (Yellow tag) & advance"),
            ("D", "Reject (Red tag) & advance"),
            ("X", "Clear app tags (stay on photo)"),
            ("Cmd + Z", "Undo last tag change & jump back")
        ]),
        ("Navigation & Zoom", [
            ("←  /  →", "Previous / Next photo"),
            ("K  /  J", "Previous / Next photo (right-hand triage)"),
            ("Space  /  Z", "100% (1:1) zoom on face or cursor (hold or tap)"),
            ("Tab", "Cycle detected faces while zoomed")
        ]),
        ("Views & Ranking", [
            ("G", "Toggle Grouped Grid view (Folder / Burst / Layer)"),
            ("C", "Compare 2–4 shots side-by-side (auto-loads burst)"),
            ("B", "Battle Mode (head-to-head Elo ranking)"),
            ("I", "Toggle HUD overlay"),
            ("F", "Toggle Filmstrip"),
            ("Cmd + O", "Open folder"),
            ("?", "Toggle this cheat sheet")
        ]),
        ("Battle Mode", [
            ("←  /  →", "Pick Left / Right winner"),
            ("=", "Record tie"),
            ("↓", "Demote both photos one layer")
        ])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Keyboard Shortcuts")
                    .font(.title2.bold())
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(sections, id: \.title) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.title.uppercased())
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)

                            ForEach(section.rows, id: \.key) { row in
                                HStack {
                                    Text(row.key)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                                        .frame(width: 110, alignment: .leading)
                                    Text(row.desc)
                                        .font(.system(size: 12))
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 470, height: 480)
    }
}

struct SettingsSheet: View {
    @ObservedObject var store: PhotoStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Preferences")
                    .font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Form {
                Toggle("Include subfolders (group by event folder)", isOn: Binding(
                    get: { store.preferences.includeSubfolders },
                    set: { val in store.updatePreferences { $0.includeSubfolders = val } }
                ))

                Toggle("Automatically check for updates on launch", isOn: Binding(
                    get: { store.preferences.autoCheckUpdates },
                    set: { val in store.updatePreferences { $0.autoCheckUpdates = val } }
                ))

                HStack {
                    Text("Version v\(store.updater.currentVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check for Updates…") {
                        store.showSettingsSheet = false
                        store.updater.checkForUpdates(silent: false)
                    }
                    .controlSize(.small)
                }

                Picker("Space / Z zoom behavior", selection: Binding(
                    get: { store.preferences.zoomBehavior },
                    set: { val in store.updatePreferences { $0.zoomBehavior = val } }
                )) {
                    ForEach(ZoomBehavior.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }

                VStack(alignment: .leading) {
                    Text("Burst detection gap: \(String(format: "%.1fs", store.preferences.burstThresholdSeconds))")
                    Slider(
                        value: Binding(
                            get: { store.preferences.burstThresholdSeconds },
                            set: { val in store.updatePreferences { $0.burstThresholdSeconds = val } }
                        ),
                        in: 0.5...5.0,
                        step: 0.5
                    )
                }

                VStack(alignment: .leading) {
                    Text("Image cache RAM budget: \(store.preferences.cacheBudgetMB) MB")
                    Slider(
                        value: Binding(
                            get: { Double(store.preferences.cacheBudgetMB) },
                            set: { val in store.updatePreferences { $0.cacheBudgetMB = Int(val.rounded()) } }
                        ),
                        in: 512...4096,
                        step: 256
                    )
                }
            }
            .formStyle(.grouped)
        }
        .padding(20)
        .frame(width: 460, height: 400)
    }
}
