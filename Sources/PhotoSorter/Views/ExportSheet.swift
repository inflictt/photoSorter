import SwiftUI
import AppKit

struct ExportSheet: View {
    @ObservedObject var store: PhotoStore
    @Environment(\.dismiss) private var dismiss

    enum ExportSelection: String, CaseIterable, Identifiable {
        case keepPlus = "Keep + Shortlist + Hero"
        case shortlistPlus = "Shortlist + Hero"
        case hero = "Hero Only"
        case topByElo = "Top N by Battle Rank"

        var id: String { rawValue }
    }

    @State private var selection: ExportSelection = .keepPlus
    @State private var topN: Int = 100
    @State private var preserveSubfolders: Bool = true
    @State private var copyRAWAndJPEG: Bool = true
    @State private var isWorking: Bool = false
    @State private var progressText: String = ""
    @State private var progressValue: Double = 0
    @State private var summaryMessage: String?
    @State private var confirmTrash: Bool = false

    private var photosToExport: [PhotoItem] {
        switch selection {
        case .keepPlus:
            return store.allPhotos.filter { $0.tag?.isKeepOrHigher == true }
        case .shortlistPlus:
            return store.allPhotos.filter { $0.tag == .shortlist || $0.tag == .hero }
        case .hero:
            return store.allPhotos.filter { $0.tag == .hero }
        case .topByElo:
            return store.rankedPhotos(matching: .keepPlus, limit: max(1, topN))
        }
    }

    private var rejectedPhotos: [PhotoItem] {
        store.allPhotos.filter { $0.tag == .reject }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Finish & Export")
                        .font(.title2.bold())
                    Text("All Finder tags are already saved on disk. Run safe batch actions below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            // Summary tally strip
            HStack(spacing: 12) {
                statPill("Hero", count: store.tallies.hero, color: PhotoTag.hero.color)
                statPill("Shortlist", count: store.tallies.shortlist, color: PhotoTag.shortlist.color)
                statPill("Keep", count: store.tallies.keep, color: PhotoTag.keep.color)
                statPill("Maybe", count: store.tallies.maybe, color: PhotoTag.maybe.color)
                statPill("Reject", count: store.tallies.reject, color: PhotoTag.reject.color)
                statPill("Untagged", count: store.tallies.untagged, color: .secondary)
            }

            Divider()

            // Export Copies Section
            VStack(alignment: .leading, spacing: 10) {
                Text("1. Copy Selected Photos to a New Folder")
                    .font(.headline)

                Picker("Include:", selection: $selection) {
                    ForEach(ExportSelection.allCases) { opt in
                        Text(opt.rawValue).tag(opt)
                    }
                }
                .pickerStyle(.radioGroup)

                if selection == .topByElo {
                    HStack {
                        Text("Top count from Keep+ pool:")
                            .font(.subheadline)
                        TextField("N", value: $topN, format: .number)
                            .frame(width: 72)
                            .textFieldStyle(.roundedBorder)
                        Text("(max \(store.tallies.keepPlus))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("Preserve subfolder structure (e.g. event folders)", isOn: $preserveSubfolders)
                Toggle("Include both RAW & JPEG when paired", isOn: $copyRAWAndJPEG)

                let exportCount = photosToExport.count
                let fileCount = photosToExport.reduce(0) { $0 + (copyRAWAndJPEG ? $1.fileURLs.count : 1) }

                HStack {
                    Text("\(exportCount) photos (\(fileCount) files) ready · Uses fast APFS clone on same drive")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        startCopy()
                    } label: {
                        Label("Choose Folder & Copy…", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(exportCount == 0 || isWorking)
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            // Trash Rejects Section
            VStack(alignment: .leading, spacing: 8) {
                Text("2. Move Rejected Photos to macOS Trash")
                    .font(.headline)

                let rejCount = rejectedPhotos.count
                let rejFiles = rejectedPhotos.reduce(0) { $0 + $1.fileURLs.count }

                HStack {
                    Text("Moves \(rejCount) rejected photos (\(rejFiles) files incl. paired RAW/JPEG) to Trash. Recoverable until Trash is emptied.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(role: .destructive) {
                        confirmTrash = true
                    } label: {
                        Label("Trash Rejects…", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .disabled(rejCount == 0 || isWorking)
                }
            }
            .padding(12)
            .background(PhotoTag.reject.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

            if isWorking {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progressValue)
                    Text(progressText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let summaryMessage {
                Text(summaryMessage)
                    .font(.callout)
                    .foregroundStyle(PhotoTag.keep.color)
            }
        }
        .padding(22)
        .frame(width: 560)
        .confirmationDialog(
            "Move \(rejectedPhotos.count) rejected photos to Trash?",
            isPresented: $confirmTrash,
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) {
                startTrash()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Both paired RAW and JPEG files will be moved to macOS Trash. You can restore them from Trash anytime.")
        }
    }

    private func statPill(_ title: String, count: Int, color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private func startCopy() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Copy Here"
        panel.message = "Choose destination folder for exported photos."
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        let targets = photosToExport
        let keepFolders = preserveSubfolders
        let includeBoth = copyRAWAndJPEG

        isWorking = true
        progressValue = 0
        progressText = "Copying 0 / \(targets.count)…"
        summaryMessage = nil

        Task {
            let result = await ExportService.copyPhotos(
                targets,
                to: dest,
                preserveSubfolders: keepFolders,
                copyRAWAndJPEG: includeBoth
            ) { done, total in
                Task { @MainActor in
                    progressValue = total == 0 ? 1 : Double(done) / Double(total)
                    progressText = "Copying \(done) / \(total)…"
                }
            }
            await MainActor.run {
                isWorking = false
                progressValue = 1
                if result.errors.isEmpty {
                    let skipNote = result.skippedFiles > 0 ? " (\(result.skippedFiles) already existed)" : ""
                    summaryMessage = "Copied \(result.copiedPhotos) photos (\(result.copiedFiles) files) to \(dest.lastPathComponent)\(skipNote)."
                } else {
                    summaryMessage = "Copied \(result.copiedPhotos) photos with \(result.errors.count) error(s): \(result.errors.first ?? "")"
                }
            }
        }
    }

    private func startTrash() {
        let targets = rejectedPhotos
        isWorking = true
        progressValue = 0
        progressText = "Moving rejects to Trash…"
        summaryMessage = nil

        Task {
            let result = await ExportService.trashPhotos(targets) { done, total in
                Task { @MainActor in
                    progressValue = total == 0 ? 1 : Double(done) / Double(total)
                    progressText = "Trashing \(done) / \(total)…"
                }
            }
            await MainActor.run {
                isWorking = false
                progressValue = 1
                store.removeItemsFromMemory(ids: Set(targets.map(\.id)))
                if result.errors.isEmpty {
                    summaryMessage = "Moved \(result.trashedPhotos) photos (\(result.trashedFiles) files) to Trash."
                } else {
                    summaryMessage = "Trashed \(result.trashedPhotos) photos with \(result.errors.count) error(s): \(result.errors.first ?? "")"
                }
            }
        }
    }
}
