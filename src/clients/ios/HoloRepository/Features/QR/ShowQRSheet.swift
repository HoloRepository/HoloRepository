//
//  ShowQRSheet.swift
//
//
//  Created by Ng Xin Ning on 08/12/2026.
//

import CoreImage.CIFilterBuiltins
import SwiftUI

/// The doctor shows this to the patient: a QR code for one record (`ScanLink`), including the server address so
/// the patient's phone knows where to download it from.
struct ShowQRSheet: View {
    let record: APIRecord
    /// The server the record is on.
    let serverAddress: String

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    private var link: ScanLink {
        ScanLink(recordID: record.id, serverAddress: serverAddress)
    }

    /// 127.0.0.1 and localhost only mean "this device", so another phone can't use them.
    private var isLocalOnly: Bool {
        guard let host = HoloServerSettings.url(from: serverAddress)?.host()?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.m) {
                    Text("Ask the patient to open HoloRepository, choose Patient, and scan this code.")
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    if let image = QRCode.image(for: link.url.absoluteString) {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(1, contentMode: .fit)
                            .frame(maxWidth: 320)
                            .accessibilityLabel("QR code for \(record.title)")
                    } else {
                        ContentUnavailableView("Can't make the QR code", systemImage: "qrcode")
                    }

                    VStack(spacing: Theme.Spacing.xs) {
                        Text(record.title)
                            .font(.headline)
                        Text(serverAddress)
                            .font(.subheadline)
                            .monospaced()
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)

                    if isLocalOnly {
                        Label("The server address is \(serverAddress), which only works on this device. Set the computer's network address in Settings so the patient's phone can reach it.",
                              systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(Theme.pending)
                            .cardStyle()
                    }

                    ShareLink(item: link.url) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                            .frame(minHeight: 44)
                    }

                    Text("Anyone with this code can open this scan: the server has no sign-in.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(Theme.Spacing.m)
            }
            .navigationTitle("Show QR to patient")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        // A QR code is always black on white so cameras can read it, whatever the phone's setting.
        .environment(\.colorScheme, .light)
    }
}

/// Makes QR code images with Core Image.
enum QRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
