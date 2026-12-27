import SwiftUI
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

struct TVCastPopover: View {
    @ObservedObject var cast: TVCastServer
    @State private var copiedTV = false
    @State private var copiedRemote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 7) {
                    Image(systemName: cast.isRunning ? "tv.fill" : "tv")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(cast.isRunning ? PhotoTag.keep.color : .secondary)
                    Text("Cast to TV (Wi-Fi)")
                        .font(.headline)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { cast.isRunning },
                    set: { on in
                        if on { cast.start() } else { cast.stop() }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }

            Text("Works on your iFFALCON Android TV via its browser or Google Chrome Cast tab — no AirPlay required.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let error = cast.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(PhotoTag.reject.color)
            }

            if cast.isRunning, let tvURL = cast.tvURLString {
                Divider()

                // Live status
                HStack(spacing: 6) {
                    Circle()
                        .fill(cast.connectedViewers > 0 ? PhotoTag.keep.color : .orange)
                        .frame(width: 8, height: 8)
                    Text(cast.connectedViewers == 0
                         ? "Waiting for TV or browser to connect…"
                         : "\(cast.connectedViewers) viewer\(cast.connectedViewers == 1 ? "" : "s") connected")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(cast.connectedViewers > 0 ? PhotoTag.keep.color : .secondary)
                }

                // Option 1: Open in TV Browser / QR
                HStack(alignment: .top, spacing: 12) {
                    if let qr = generateQRCode(from: tvURL) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 96, height: 96)
                            .padding(6)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Open on your TV browser:")
                            .font(.system(size: 11, weight: .semibold))
                        Text(tvURL)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))

                        HStack(spacing: 6) {
                            Button(copiedTV ? "Copied!" : "Copy TV URL") {
                                copyToClipboard(tvURL)
                                copiedTV = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedTV = false }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if let local = cast.localhostTVURL {
                                Button("Open for Chrome Cast") {
                                    NSWorkspace.shared.open(local)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }

                        Text("Chrome tip: click Open, then ⋮ → Cast → iFFALCON TV.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }

                Divider()

                // Display options
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Show Keep / Shortlist / Hero badge on TV", isOn: $cast.showTagBadge)
                        .font(.system(size: 12))
                    Toggle("Show filename & counter on TV", isOn: $cast.showFilename)
                        .font(.system(size: 12))
                    Toggle("Allow couch voting from phones (/remote)", isOn: $cast.allowRemoteVoting)
                        .font(.system(size: 12))
                }

                if cast.allowRemoteVoting, let remoteURL = cast.remoteURLString {
                    HStack(spacing: 6) {
                        Text("Phone remote:")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(remoteURL)
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button(copiedRemote ? "Copied" : "Copy") {
                            copyToClipboard(remoteURL)
                            copiedRemote = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedRemote = false }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(7)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
            } else {
                Button {
                    cast.start()
                } label: {
                    Label("Start TV Cast Server", systemImage: "tv.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func generateQRCode(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
