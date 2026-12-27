import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct PhotoSorterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = PhotoStore()

    var body: some Scene {
        WindowGroup("PhotoSorter") {
            MainView(store: store)
        }
        .windowStyle(.titleBar)
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    store.updater.checkForUpdates(silent: false)
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") {
                    store.promptOpenFolder()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Rescan Folder") {
                    store.rescanCurrentFolder()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store.rootFolderURL == nil)
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo Last Tag") {
                    store.undoLastAction()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!store.canUndo)
            }

            CommandMenu("View") {
                Button("Loupe View") { store.viewMode = .loupe }
                Button("Grouped Grid View (G)") { store.viewMode = .grid }
                Button("Compare Mode (C)") { store.enterCompareMode() }
                Button("Battle Mode (B)") { store.toggleBattleMode() }
                Divider()
                Button("Toggle HUD (I)") { store.toggleHUD() }
                Button("Toggle Filmstrip (F)") { store.toggleFilmstrip() }
            }
        }
    }
}
