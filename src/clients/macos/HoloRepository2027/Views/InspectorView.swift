import SwiftUI

/// Right-hand panel: scan details and 3D options.
struct InspectorView: View {
    @Environment(AppModel.self) private var model
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        if !viewer.isShowingSomething || viewer.status == .starting {
            ContentUnavailableView("No scan open", systemImage: "sidebar.right",
                                   description: Text("Scan details and 3D options appear here once a scan is open."))
        } else if let job = viewer.loadedResult {
            Form {
                ResultSection(job: job)
                ResultViewSection(job: job)
                OrgansSection()
            }
            .formStyle(.grouped)
            .disabled(viewer.status != .ready)
        } else {
            Form {
                ScanSection()
                ThreeDSection()
            }
            .formStyle(.grouped)
            .disabled(viewer.status != .ready)
        }
    }
}

// MARK: - Scan

private struct ScanSection: View {
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        Section("Scan") {
            if let scan = viewer.loadedScan {
                LabeledContent("Name") {
                    Text(scan.name).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                LabeledContent("Format", value: scan.format.title)
                if !scan.modality.isEmpty { LabeledContent("Modality", value: scan.modality) }
                LabeledContent("Recent scans", value: scan.isRecent ? "Yes" : "No (opened this session)")
                if let folder = scan.imageFiles.first?.deletingLastPathComponent() {
                    LabeledContent("Location") {
                        Text(Self.abbreviated(folder)).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    }
                    .help("Where the scan's files are: \(folder.path). The app reads them from here and never copies them.")
                }
                if !viewer.volumeInfo.isEmpty {
                    Text(viewer.volumeInfo).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Shows paths in the home folder as "~/…" (the sandbox's own home is a container folder,
    /// so the real one is looked up).
    private static func abbreviated(_ url: URL) -> String {
        guard let entry = getpwuid(getuid()) else { return url.path }
        let home = String(cString: entry.pointee.pw_dir)
        return url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }
}

// MARK: - 3D

private struct ThreeDSection: View {
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Show scan in 3D as")
                Picker("Show scan in 3D as", selection: Binding(get: { viewer.renderPreset }, set: { viewer.setRenderPreset($0) })) {
                    ForEach(RenderPreset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help(viewer.renderPreset.help)
            }
            Text(viewer.renderPreset.help).font(.caption).foregroundStyle(.secondary)

            LabeledContent("Lighting") {
                Slider(value: Binding(get: { viewer.lighting }, set: { viewer.setLighting($0) }), in: 0...1) {
                    Text("Lighting")
                } minimumValueLabel: {
                    Image(systemName: "sun.min")
                } maximumValueLabel: {
                    Image(systemName: "sun.max")
                }
                .labelsHidden()
            }
            .help("Adds shading so surfaces look solid")

            Toggle("Cut away the front half", isOn: Binding(get: { viewer.cutaway }, set: { viewer.setCutaway($0) }))
                .help("Slices the 3D view open so you can see inside")
        } header: {
            Text("3D view")
        } footer: {
            Text("Drag the 3D view to rotate it. Scroll to zoom.").font(.caption2)
        }
    }
}

// MARK: - Server results

private struct ResultSection: View {
    let job: ServerJob

    var body: some View {
        Section("Server results") {
            LabeledContent("Scan") {
                Text(job.scanName).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            LabeledContent("Sent", value: job.sentAt.formatted(date: .abbreviated, time: .shortened))
            LabeledContent("Server") {
                Text(job.server.absoluteString).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            LabeledContent("Model", value: ServerJobs.modelTitle)
            if !job.addons.isEmpty {
                LabeledContent("Add-ons", value: job.addons.map(\.title).joined(separator: ", "))
            }
        }
    }
}

private struct ResultViewSection: View {
    @Environment(ViewerController.self) private var viewer
    let job: ServerJob

    var body: some View {
        Section {
            if viewer.shownMeshStyle != nil {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("3D model")
                        Spacer()
                        if let progress = viewer.meshProgress {
                            Text(progress).font(.caption).foregroundStyle(.secondary)
                            ProgressView().controlSize(.mini)
                        }
                    }
                    // Results from before the server made textured models have only the coloured one.
                    let styles = MeshStyle.allCases.filter { job.meshFile($0) != nil }
                    Picker("3D model", selection: Binding(get: { viewer.pickedMeshStyle }, set: { viewer.setMeshStyle($0) })) {
                        ForEach(styles) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(viewer.meshProgress != nil || styles.count < 2)
                    .help(styles.count < 2 ? "This result has only the coloured model. Results from newer versions of the server have both."
                                           : viewer.pickedMeshStyle.help)
                }
                if let error = viewer.meshError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                OpacitySlider(title: "Model opacity", value: Binding(get: { viewer.meshOpacity }, set: { viewer.setMeshOpacity($0) }))
                    .help("How see-through the 3D model is")
            }
            if job.labelsFile != nil {
                OpacitySlider(title: "Organ colours", value: Binding(get: { viewer.labelOpacity }, set: { viewer.setLabelOpacity($0) }))
                    .help("How strongly the organs are coloured in on the slices")
            }
        } header: {
            Text("View")
        } footer: {
            Text(viewer.shownMeshStyle == nil
                 ? "The server made no 3D model for this scan."
                 : "The 3D view shows the model; the slices show the scan with the organs coloured in.")
                .font(.caption2)
        }
    }
}

private struct OpacitySlider: View {
    let title: String
    let value: Binding<Double>

    var body: some View {
        LabeledContent(title) {
            Slider(value: value, in: 0...1) {
                Text(title)
            } minimumValueLabel: {
                Image(systemName: "circle.dotted")
            } maximumValueLabel: {
                Image(systemName: "circle.fill")
            }
            .labelsHidden()
        }
    }
}

private struct OrgansSection: View {
    @Environment(ViewerController.self) private var viewer
    @State private var filter = ""

    private var shown: [Organ] {
        let text = filter.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? viewer.organs : viewer.organs.filter { $0.name.localizedCaseInsensitiveContains(text) }
    }

    private var organsPlaceholder: String {
        switch viewer.status {
        case .ready: "The server found no organs in this scan."
        case .failed: "The results couldn't be shown."
        default: "Loading…"
        }
    }

    var body: some View {
        Section {
            if viewer.organs.isEmpty {
                Text(organsPlaceholder)
                    .foregroundStyle(.secondary)
            } else {
                TextField("Find", text: $filter, prompt: Text("Find an organ"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                ForEach(shown) { organ in
                    OrganRow(organ: organ)
                }
                if shown.isEmpty {
                    Text("No organ matches “\(filter)”.").foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack {
                Text("Organs (\(viewer.organs.count))")
                Spacer()
                if !viewer.organs.isEmpty {
                    Button(viewer.hiddenOrgans.isEmpty ? "Hide All" : "Show All") {
                        viewer.setAllOrgansHidden(viewer.hiddenOrgans.isEmpty)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        } footer: {
            if !viewer.organs.isEmpty {
                Text(viewer.hidesOrgansIn3D
                     ? "Click an organ to move the crosshair to it. Untick an organ to hide it on the slices and in the 3D model. Right-click an organ to show only that one."
                     : "Click an organ to move the crosshair to it. Untick an organ to take its colour off the slices. This server doesn't say where each organ is in the 3D model, so the model always shows every organ.")
                    .font(.caption2)
            }
        }
        .onChange(of: viewer.loadedResult?.id) { filter = "" } // a new result starts unfiltered
    }
}

private struct OrganRow: View {
    @Environment(ViewerController.self) private var viewer
    let organ: Organ

    var body: some View {
        let hidden = viewer.hiddenOrgans.contains(organ.id)
        HStack(spacing: 8) {
            Toggle(organ.name, isOn: Binding(get: { !hidden }, set: { viewer.setHidden(organ, !$0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help("\(hidden ? "Show" : "Hide") \(organ.name) \(viewer.hidesOrgansIn3D ? "on the slices and in 3D" : "on the slices")")
            Button {
                viewer.goTo(organ)
            } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(organ.colour)
                        .frame(width: 12, height: 12)
                        .opacity(hidden ? 0.3 : 1)
                    Text(organ.name)
                        .foregroundStyle(hidden ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Self.volume(organ.millilitres))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Move the crosshair to \(organ.name)")
        }
        .contextMenu {
            Button("Show Only \(organ.name)") { viewer.showOnly(organ) }
            Button("Show All Organs") { viewer.setAllOrgansHidden(false) }
                .disabled(viewer.hiddenOrgans.isEmpty)
            Divider()
            Button("Go to \(organ.name)") { viewer.goTo(organ) }
        }
    }

    /// "1,520 mL", "4.2 mL", "< 0.1 mL"
    private static func volume(_ millilitres: Double) -> String {
        if millilitres < 0.05 { return "< 0.1 mL" }
        let digits = millilitres < 10 ? 1 : 0
        return millilitres.formatted(.number.precision(.fractionLength(digits))) + " mL"
    }
}
