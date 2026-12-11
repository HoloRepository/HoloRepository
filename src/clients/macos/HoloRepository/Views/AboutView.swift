import SwiftUI

enum AboutWindow {
    static let id = "about"
}

/// HoloRepository ▸ About HoloRepository: the app's version, and credit for everything it is built with.
struct AboutView: View {
    @State private var licence: Licence?

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            VStack(spacing: 4) {
                Text("HoloRepository").font(.title.weight(.semibold))
                Text(Self.version).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text("Opens CT scans and shows them as slices and in 3D, and sends them to the HoloRepository server, which finds the organs in them.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Built with").font(.headline)
                Credit(name: "NiiVue", link: "https://github.com/niivue/niivue",
                       detail: "Draws the scans and 3D models. BSD 2-Clause licence.") {
                    licence = .niivue
                }
                Credit(name: "dcm2niix", link: "https://github.com/rordenlab/dcm2niix",
                       detail: "Turns DICOM files into one volume. BSD licence.") {
                    licence = .dcm2niix
                }
                Credit(name: "The HoloRepository server", link: nil,
                       detail: "Finds the organs. Its organ names, tissue textures and 3D shading are used here, so results look the same as on its own viewer. The textures were made by the team.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String {
                Text(copyright).font(.caption).foregroundStyle(.secondary)
            }
            Link("GitHub Page", destination: Self.repository)
                .font(.caption)
                .padding(.top, -10) // sits close under the line above, like one footer
                .help(Self.repository.absoluteString)
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 22)
        .frame(width: 420)
        .sheet(item: $licence) { licence in
            LicenceView(licence: licence)
        }
    }

    /// "Version 0.1.0", the same version the Android app shows.
    private static var version: String {
        "Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")"
    }

    /// The project's code, for all its apps and the server.
    private static let repository = URL(string: "https://github.com/HoloRepository/HoloRepository")!
}

private struct Credit: View {
    let name: String
    let link: String?
    let detail: String
    var showLicence: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let link, let url = URL(string: link) {
                    Link(name, destination: url).fontWeight(.medium)
                } else {
                    Text(name).fontWeight(.medium)
                }
                if let showLicence {
                    Button("Licence", action: showLicence)
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("The licence, and those of the libraries bundled inside it")
                }
            }
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The licence texts that ship inside the app, in `WebViewer/vendor/<name>/`.
private enum Licence: String, Identifiable {
    case niivue, dcm2niix

    var id: String { rawValue }

    var title: String {
        switch self {
        case .niivue: "NiiVue"
        case .dcm2niix: "dcm2niix"
        }
    }

    /// Its own licence, then those of the libraries bundled inside it.
    var text: String {
        let folder = Bundle.main.resourceURL!.appending(path: "WebViewer/vendor/\(rawValue)", directoryHint: .isDirectory)
        let parts = ["LICENSE", "NOTICES"].compactMap { try? String(contentsOf: folder.appending(path: $0), encoding: .utf8) }
        return parts.isEmpty ? "The licence file couldn't be read." : parts.joined(separator: "\n\n")
    }
}

private struct LicenceView: View {
    let licence: Licence
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(licence.title) licence").font(.headline)
            ScrollView {
                Text(licence.text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(.background.secondary, in: .rect(cornerRadius: 6))
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
    }
}
