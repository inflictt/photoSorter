import SwiftUI
import AppKit

struct UpdateSheet: View {
    @ObservedObject var updater: UpdateService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 26))
                    .foregroundStyle(iconColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("PhotoSorter Updates")
                        .font(.title3.bold())
                    Text("Current version: v\(updater.currentVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            content

            HStack {
                if case .available(let release) = updater.state {
                    Button("View on GitHub") {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                switch updater.state {
                case .downloading:
                    Button("Cancel") {
                        updater.cancelDownload()
                    }
                    .buttonStyle(.bordered)

                case .available(let release):
                    Button("Later") {
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    Button("Install & Relaunch") {
                        updater.downloadAndInstall(release: release)
                    }
                    .buttonStyle(.borderedProminent)

                case .verifying, .installing:
                    EmptyView()

                default:
                    Button("Check Again") {
                        updater.checkForUpdates(silent: false)
                    }
                    .buttonStyle(.bordered)
                    .disabled(updater.state == .checking)

                    Button("Close") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    @ViewBuilder
    private var content: some View {
        switch updater.state {
        case .idle:
            Text("Check GitHub Releases for a newer version of PhotoSorter.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

        case .checking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Checking GitHub Releases…")
                    .font(.subheadline)
            }
            .padding(.vertical, 8)

        case .upToDate:
            VStack(alignment: .leading, spacing: 4) {
                Text("You're up to date!")
                    .font(.headline)
                    .foregroundStyle(PhotoTag.keep.color)
                Text("PhotoSorter v\(updater.currentVersion) is the latest published version.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)

        case .available(let release):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("\(release.tagName) is available")
                        .font(.headline)
                    if let size = release.macZipAsset?.size, size > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                }

                if let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    ScrollView {
                        Text(notes)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 120)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }

                Text("Downloads from GitHub, verifies SHA-256 checksum, replaces PhotoSorter.app, and relaunches automatically. Previous version is kept in Trash as a backup.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .downloading(let progress, let version):
            VStack(alignment: .leading, spacing: 8) {
                Text("Downloading \(version)… \(Int((progress * 100).rounded()))%")
                    .font(.subheadline.weight(.medium))
                ProgressView(value: progress)
            }
            .padding(.vertical, 6)

        case .verifying:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Verifying SHA-256 checksum…")
                    .font(.subheadline)
            }
            .padding(.vertical, 8)

        case .installing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Installing update and relaunching…")
                    .font(.subheadline)
            }
            .padding(.vertical, 8)

        case .error(let msg):
            Text(msg)
                .font(.subheadline)
                .foregroundStyle(PhotoTag.reject.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var iconName: String {
        switch updater.state {
        case .available: return "arrow.down.circle.fill"
        case .upToDate: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        default: return "arrow.triangle.2.circlepath.circle.fill"
        }
    }

    private var iconColor: Color {
        switch updater.state {
        case .available: return PhotoTag.shortlist.color
        case .upToDate: return PhotoTag.keep.color
        case .error: return PhotoTag.reject.color
        default: return .accentColor
        }
    }
}
