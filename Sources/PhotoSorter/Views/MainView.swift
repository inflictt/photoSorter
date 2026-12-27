import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MainView: View {
    @ObservedObject var store: PhotoStore
    @ObservedObject private var cast: TVCastServer
    @ObservedObject private var updater: UpdateService
    @State private var eventMonitor: KeyboardEventBridge?
    @State private var isDropTargeted: Bool = false

    init(store: PhotoStore) {
        self.store = store
        self._cast = ObservedObject(wrappedValue: store.tvCast)
        self._updater = ObservedObject(wrappedValue: store.updater)
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.rootFolderURL != nil {
                topToolbar
                Divider().opacity(0.35)
                activeContent
            } else {
                welcomeView
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .background(Color(red: 0.06, green: 0.06, blue: 0.07))
        .preferredColorScheme(.dark)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(Color.accentColor.opacity(0.08))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toastMessage {
                Text(toast)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.82), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.7))
                    .padding(.bottom, store.viewMode == .loupe && store.preferences.showFilmstrip ? 96 : 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.16), value: store.toastMessage)
        .sheet(isPresented: $store.showExportSheet) {
            ExportSheet(store: store)
        }
        .sheet(isPresented: $store.showShortcutsSheet) {
            ShortcutsSheet()
        }
        .sheet(isPresented: $store.showSettingsSheet) {
            SettingsSheet(store: store)
        }
        .sheet(isPresented: $updater.showUpdateSheet) {
            UpdateSheet(updater: updater)
        }
        .alert(
            "Finder Tag Error",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )
        ) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .onAppear {
            let bridge = KeyboardEventBridge(store: store)
            bridge.start()
            eventMonitor = bridge
        }
        .onDisappear {
            eventMonitor?.stop()
            eventMonitor = nil
        }
    }

    // MARK: - Top Bar

    private var topToolbar: some View {
        HStack(spacing: 10) {
            // Folder menu + event filter
            Button {
                store.promptOpenFolder()
            } label: {
                Label("Open", systemImage: "folder")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if store.hasSubfolders {
                Menu {
                    Button {
                        store.folderFilter = nil
                    } label: {
                        if store.folderFilter == nil {
                            Label("All Folders (\(store.tallies.total))", systemImage: "checkmark")
                        } else {
                            Text("All Folders (\(store.tallies.total))")
                        }
                    }
                    Divider()
                    ForEach(store.folderSummaries) { summary in
                        Button {
                            store.folderFilter = summary.relativeFolder
                        } label: {
                            let text = "\(summary.label)  (\(summary.taggedCount)/\(summary.totalCount))"
                            if store.folderFilter == summary.relativeFolder {
                                Label(text, systemImage: "checkmark")
                            } else {
                                Text(text)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10))
                        Text(activeFolderLabel)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            } else if let root = store.rootFolderURL {
                Text(root.lastPathComponent)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Divider().frame(height: 18)

            // Quick Filter Chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    filterChip(.all, count: store.tallies.total)
                    filterChip(.untagged, count: store.tallies.untagged)
                    filterChip(.keepPlus, count: store.tallies.keepPlus)
                    filterChip(.shortlistPlus, count: store.tallies.shortlistPlus)
                    filterChip(.hero, count: store.tallies.hero)
                    filterChip(.maybe, count: store.tallies.maybe)
                    filterChip(.reject, count: store.tallies.reject)
                }
            }

            if store.isScanning {
                ProgressView()
                    .controlSize(.mini)
                    .help("Indexing \(store.scanCount) photos…")
            }

            Spacer(minLength: 4)

            // View Mode Switcher
            HStack(spacing: 2) {
                ForEach(ViewMode.allCases) { mode in
                    let active = store.viewMode == mode
                    Button {
                        if mode == .compare {
                            store.enterCompareMode()
                        } else if mode == .battle {
                            store.viewMode = .battle
                            store.prepareNextBattlePair()
                        } else {
                            store.viewMode = mode
                        }
                    } label: {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 11, weight: active ? .bold : .regular))
                            .foregroundStyle(active ? .white : .secondary)
                            .frame(width: 26, height: 22)
                            .background(active ? Color.white.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .help(mode.label)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))

            // Update available pill
            if let release = updater.availableRelease {
                Button {
                    updater.showUpdateSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                        Text(release.tagName)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(PhotoTag.shortlist.color.opacity(0.9), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Update available: \(release.tagName)")
            }

            // TV Cast button (local Wi-Fi / Android TV / Chrome Cast)
            Button {
                store.showTVCastPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: cast.isRunning ? "tv.fill" : "tv")
                        .font(.system(size: 12, weight: cast.isRunning ? .semibold : .regular))
                    if cast.isRunning && cast.connectedViewers > 0 {
                        Text("\(cast.connectedViewers)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                }
                .foregroundStyle(cast.isRunning ? PhotoTag.keep.color : .primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(cast.isRunning ? PhotoTag.keep.color.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("Cast to TV (Wi-Fi / Android TV / Chrome Cast)")
            .popover(isPresented: $store.showTVCastPopover, arrowEdge: .bottom) {
                TVCastPopover(cast: cast)
            }

            // Utilities
            Button {
                store.showExportSheet = true
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                store.showShortcutsSheet = true
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .help("Keyboard shortcuts (?)")

            Button {
                store.showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .help("Preferences")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private var activeFolderLabel: String {
        guard let active = store.folderFilter else { return "All Folders" }
        return store.folderSummaries.first(where: { $0.relativeFolder == active })?.label ?? active
    }

    private func filterChip(_ f: PhotoFilter, count: Int) -> some View {
        let active = store.filter == f
        return Button {
            store.filter = f
            if store.viewMode == .battle {
                store.prepareNextBattlePair()
            }
        } label: {
            HStack(spacing: 4) {
                if f != .all && f != .untagged {
                    Circle()
                        .fill(f.accentColor)
                        .frame(width: 6, height: 6)
                }
                Text(f.rawValue)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(active ? .white.opacity(0.85) : .secondary)
            }
            .foregroundStyle(active ? .white : .white.opacity(0.75))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                active ? f.accentColor.opacity(f == .all || f == .untagged ? 0.22 : 0.34) : Color.white.opacity(0.05),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(active ? f.accentColor.opacity(0.7) : Color.clear, lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var activeContent: some View {
        switch store.viewMode {
        case .loupe:
            LoupeContainerView(store: store)
        case .grid:
            GridView(store: store)
        case .compare:
            CompareView(store: store)
        case .battle:
            BattleView(store: store)
        }
    }

    // MARK: - Welcome Screen

    private var welcomeView: some View {
        VStack(spacing: 26) {
            Spacer()

            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.24, green: 0.80, blue: 0.44).opacity(0.28),
                                         Color(red: 0.72, green: 0.44, blue: 0.98).opacity(0.28)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 82, height: 82)
                    Image(systemName: "photo.stack.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.white)
                }

                Text("PhotoSorter")
                    .font(.system(size: 30, weight: .bold))
                Text("Zero-lag native macOS photo culler with Finder-tagged layers,\ngrouped event folders, burst compare, and head-to-head ranking.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 10) {
                Button {
                    store.promptOpenFolder()
                } label: {
                    Label("Open Photo Folder…", systemImage: "folder.badge.plus")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Text("or drag & drop a folder anywhere here")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Key preview pills
            HStack(spacing: 10) {
                keyPill("A / 1", "Keep", PhotoTag.keep.color)
                keyPill("2", "Shortlist", PhotoTag.shortlist.color)
                keyPill("3", "Hero", PhotoTag.hero.color)
                keyPill("S", "Maybe", PhotoTag.maybe.color)
                keyPill("D", "Reject", PhotoTag.reject.color)
                keyPill("C", "Compare", .orange)
                keyPill("B", "Battle", PhotoTag.hero.color)
            }
            .padding(.top, 4)

            if !store.recentFolders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("RECENT FOLDERS")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    ForEach(store.recentFolders.prefix(5), id: \.self) { path in
                        let url = URL(fileURLWithPath: path)
                        Button {
                            store.openFolder(url)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(.secondary)
                                Text(url.lastPathComponent)
                                    .font(.system(size: 12, weight: .medium))
                                Spacer()
                                Text(path)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: 440)
            }

            Spacer()

            HStack(spacing: 12) {
                Text("v\(updater.currentVersion)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                Button("Check for Updates") {
                    updater.checkForUpdates(silent: false)
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(updater.availableRelease != nil ? PhotoTag.shortlist.color : .secondary)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func keyPill(_ key: String, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(color.opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let first = providers.first else { return false }
        _ = first.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return }
            Task { @MainActor in
                store.openFolder(url)
            }
        }
        return true
    }
}

// MARK: - Low-Latency Local NSEvent Keyboard Bridge

@MainActor
final class KeyboardEventBridge {
    private weak var store: PhotoStore?
    private var keyDownMonitor: Any?
    private var keyUpMonitor: Any?
    private var zoomKeyDownAt: Date?
    private var zoomWasPreviouslyOn: Bool = false

    init(store: PhotoStore) {
        self.store = store
    }

    func start() {
        stop()
        keyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyUp(event) ? nil : event
        }
    }

    func stop() {
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
        if let keyUpMonitor {
            NSEvent.removeMonitor(keyUpMonitor)
            self.keyUpMonitor = nil
        }
    }

    private func isTypingInTextField() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let store else { return false }
        // Never intercept while typing inside a text field or while a modal sheet is open.
        if isTypingInTextField() { return false }
        if store.showExportSheet || store.showSettingsSheet || store.updater.showUpdateSheet { return false }

        let mods = event.modifierFlags.intersection([.command, .control, .option])
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Global Cmd shortcuts
        if mods == [.command] {
            if chars == "z" {
                store.undoLastAction()
                return true
            }
            if chars == "o" {
                store.promptOpenFolder()
                return true
            }
            return false
        }
        if !mods.isEmpty { return false }

        // Cheat sheet toggle
        if chars == "?" || (event.characters == "?") {
            store.showShortcutsSheet.toggle()
            return true
        }
        if store.showShortcutsSheet {
            if keyCode == 53 { // Esc
                store.showShortcutsSheet = false
                return true
            }
            return false
        }

        // Escape exits sub-modes back to Loupe or clears zoom
        if keyCode == 53 {
            if store.isZoomed {
                store.isZoomed = false
                return true
            }
            if store.viewMode != .loupe {
                store.viewMode = .loupe
                return true
            }
            return false
        }

        guard store.rootFolderURL != nil else { return false }

        // Battle Mode dedicated keys
        if store.viewMode == .battle {
            switch keyCode {
            case 123: // Left arrow
                store.recordBattle(outcome: .leftWins); return true
            case 124: // Right arrow
                store.recordBattle(outcome: .rightWins); return true
            case 125: // Down arrow
                store.demoteBothInBattle(); return true
            default:
                break
            }
            switch chars {
            case "=": store.recordBattle(outcome: .tie); return true
            case "b": store.toggleBattleMode(); return true
            case "g": store.viewMode = .grid; return true
            default: return false
            }
        }

        // Space (49) or Z (6): smart 100% zoom (hold to peek, quick tap to toggle)
        if keyCode == 49 || chars == "z" {
            if !event.isARepeat {
                zoomKeyDownAt = Date()
                zoomWasPreviouslyOn = store.isZoomed
                switch store.preferences.zoomBehavior {
                case .hold, .smart:
                    store.isZoomed = true
                case .toggle:
                    store.isZoomed.toggle()
                }
            }
            return true
        }

        // Tab (48): cycle detected faces while zoomed
        if keyCode == 48 && store.viewMode == .loupe && store.isZoomed {
            store.cycleFaceZoom()
            return true
        }

        // Arrow navigation
        switch keyCode {
        case 123: // Left
            store.previousPhoto(); return true
        case 124: // Right
            store.nextPhoto(); return true
        default:
            break
        }

        // Character hotkeys
        switch chars {
        case "j":
            store.nextPhoto(); return true
        case "k":
            store.previousPhoto(); return true
        case "a", "1":
            if store.viewMode == .grid && !store.selectedIDs.isEmpty {
                store.tagSelectedInGrid(with: .keep)
            } else {
                store.tagCurrent(with: .keep, advance: true)
            }
            return true
        case "2":
            if store.viewMode == .grid && !store.selectedIDs.isEmpty {
                store.tagSelectedInGrid(with: .shortlist)
            } else {
                store.tagCurrent(with: .shortlist, advance: true)
            }
            return true
        case "3":
            if store.viewMode == .grid && !store.selectedIDs.isEmpty {
                store.tagSelectedInGrid(with: .hero)
            } else {
                store.tagCurrent(with: .hero, advance: true)
            }
            return true
        case "s":
            if store.viewMode == .grid && !store.selectedIDs.isEmpty {
                store.tagSelectedInGrid(with: .maybe)
            } else {
                store.tagCurrent(with: .maybe, advance: true)
            }
            return true
        case "d":
            if store.viewMode == .grid && !store.selectedIDs.isEmpty {
                store.tagSelectedInGrid(with: .reject)
            } else {
                store.tagCurrent(with: .reject, advance: true)
            }
            return true
        case "x":
            if store.viewMode == .grid && !store.selectedIDs.isEmpty {
                store.tagSelectedInGrid(with: nil)
            } else {
                store.tagCurrent(with: nil, advance: false)
            }
            return true
        case "g":
            store.viewMode = (store.viewMode == .grid) ? .loupe : .grid
            return true
        case "c":
            store.toggleCompareMode()
            return true
        case "b":
            store.toggleBattleMode()
            return true
        case "i":
            store.toggleHUD()
            return true
        case "f":
            store.toggleFilmstrip()
            return true
        default:
            return false
        }
    }

    private func handleKeyUp(_ event: NSEvent) -> Bool {
        guard let store else { return false }
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.keyCode == 49 || chars == "z" {
            guard let downAt = zoomKeyDownAt else { return false }
            zoomKeyDownAt = nil
            let heldDuration = Date().timeIntervalSince(downAt)
            switch store.preferences.zoomBehavior {
            case .hold:
                store.isZoomed = false
            case .toggle:
                break
            case .smart:
                if heldDuration >= 0.22 {
                    // User held to peek -> snap back out
                    store.isZoomed = false
                } else {
                    // Quick tap -> toggle relative to state before tap
                    store.isZoomed = !zoomWasPreviouslyOn
                }
            }
            return true
        }
        return false
    }
}
