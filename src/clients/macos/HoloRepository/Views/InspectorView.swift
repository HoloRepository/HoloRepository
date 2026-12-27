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
            ScrollViewReader { scroller in
                Form {
                    ResultSection(job: job)
                    ResultViewSection(job: job)
                    BrightnessContrastSection()
                    MeasurementsSection()
                    OrgansSection(scroller: scroller)
                }
                .formStyle(.grouped)
                .disabled(viewer.status != .ready)
            }
        } else {
            Form {
                ScanSection()
                BrightnessContrastSection()
                MeasurementsSection()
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

// MARK: - Brightness and contrast

/// Two sliders for the slices' window: brightness (level) and contrast (width). They follow the
/// window however it is changed (dragging on the scan, a preset, Reset), and change it in turn.
private struct BrightnessContrastSection: View {
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        if let range = viewer.valueRange, let level = viewer.windowCenter, let width = viewer.windowWidth {
            let span = range.upperBound - range.lowerBound
            // The narrowest window the slider reaches: 1 HU on a CT, and as fine on files that store small
            // values (some go from 0 to 1).
            let narrowest = span / 4000
            Section {
                // Right is brighter: a lower level shows more of the scan as white.
                WindowSlider(title: "Brightness", detail: "Level \(viewer.windowNumber(level))",
                             value: Binding(get: { -level }, set: { viewer.applyWindow(center: -$0, width: width) }),
                             range: -range.upperBound ... -range.lowerBound,
                             lowSymbol: "sun.min", highSymbol: "sun.max")
                    .help("Brightness of the slices (the window level). Right is brighter.")
                // Right is more contrast: a narrower window. On a log scale, so narrow windows
                // (Brain is 80 wide, a whole CT is thousands) are as easy to set as wide ones.
                WindowSlider(title: "Contrast", detail: "Width \(viewer.windowNumber(width))",
                             value: Binding(get: { -log(max(width, narrowest)) }, set: { viewer.applyWindow(center: level, width: exp(-$0)) }),
                             range: -log(span) ... -log(narrowest),
                             lowSymbol: "circle.lefthalf.filled", highSymbol: "circle.lefthalf.striped.horizontal")
                    .help("Contrast of the slices (the window width). Right is more contrast.")
            } header: {
                Text("Slices")
            } footer: {
                Text("Dragging on the scan with the right button moves these too.")
                    .font(.caption2)
            }
        }
    }
}

private struct WindowSlider: View {
    let title: String
    let detail: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let lowSymbol: String
    let highSymbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range) {
                Text(title)
            } minimumValueLabel: {
                Image(systemName: lowSymbol)
            } maximumValueLabel: {
                Image(systemName: highSymbol)
            }
            .labelsHidden()
        }
    }
}

// MARK: - Measurements

/// The lines drawn with the Measure tool. Each can be deleted, or all of them at once.
private struct MeasurementsSection: View {
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        if !viewer.measurements.isEmpty || viewer.tool == .measurement {
            Section {
                if viewer.measurements.isEmpty {
                    Text("Drag across a slice to measure a distance.")
                        .foregroundStyle(.secondary)
                }
                ForEach(viewer.measurements) { measurement in
                    MeasurementRow(measurement: measurement)
                }
            } header: {
                HStack {
                    Text("Measurements (\(viewer.measurements.count))")
                    Spacer()
                    if !viewer.measurements.isEmpty {
                        Button("Delete All") { viewer.deleteAllMeasurements() }
                            .buttonStyle(.link)
                            .font(.caption)
                            .help("Delete every measurement line (⇧⌘⌫)")
                    }
                }
            } footer: {
                if !viewer.measurements.isEmpty {
                    Text("Click a measurement to go to its slice.").font(.caption2)
                }
            }
        }
    }
}

private struct MeasurementRow: View {
    @Environment(ViewerController.self) private var viewer
    let measurement: Measurement

    var body: some View {
        HStack(spacing: 8) {
            Button {
                viewer.goTo(measurement)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "ruler").foregroundStyle(.secondary)
                    Text(measurement.title).monospacedDigit()
                    Spacer(minLength: 4)
                    Text(measurement.view).font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Go to the slice this measurement is on")
            Button {
                viewer.deleteMeasurement(measurement)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Delete this measurement")
            .accessibilityLabel("Delete \(measurement.title) measurement")
        }
        .contextMenu {
            Button("Go to Slice") { viewer.goTo(measurement) }
            Divider()
            Button("Delete Measurement") { viewer.deleteMeasurement(measurement) }
            Button("Delete All Measurements") { viewer.deleteAllMeasurements() }
        }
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

            CameraButtons()
        } header: {
            Text("3D view")
        } footer: {
            Text("Drag the 3D view to rotate it. Scroll to zoom.").font(.caption2)
        }
    }
}

/// Buttons that turn the 3D view to look from one side of the patient.
private struct CameraButtons: View {
    @Environment(ViewerController.self) private var viewer

    var body: some View {
        LabeledContent("Look from") {
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach([CameraView.allCases.prefix(3), CameraView.allCases.suffix(3)], id: \.first) { row in
                    GridRow {
                        ForEach(row) { side in
                            Button(side.title) { viewer.lookFrom(side) }
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                                .help(side.help + " (⌃⌘\(side.shortcut.character))") // plain text, not a translation key
                        }
                    }
                }
            }
            .fixedSize()
        }
    }
}

// MARK: - Server results

private struct ResultSection: View {
    let job: ServerJob

    var body: some View {
        Section("Server results") {
            if job.displayName != job.scanName {
                LabeledContent("Name") {
                    Text(job.displayName).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
            }
            LabeledContent("Scan") {
                Text(job.scanName).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            if job.addedFromServer == true {
                LabeledContent("Added", value: "From the server's list")
            } else {
                LabeledContent("Sent", value: job.sentAt.formatted(date: .abbreviated, time: .shortened))
            }
            LabeledContent("Server") {
                Text(job.server.absoluteString).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            LabeledContent("Model", value: ServerJobs.modelTitle)
            if !job.addons.isEmpty {
                LabeledContent("Add-ons") {
                    Text(job.addonList).textSelection(.enabled)
                }
                .help(job.addons.contains(where: \.needsLicence)
                      ? "* Needs a TotalSegmentator licence on the server. Without one it was skipped."
                      : "")
            }
        }
    }
}

private struct ResultViewSection: View {
    @Environment(ViewerController.self) private var viewer
    let job: ServerJob

    var body: some View {
        Section {
            if viewer.showsMesh {
                OpacitySlider(title: "Model opacity", value: Binding(get: { viewer.meshOpacity }, set: { viewer.setMeshOpacity($0) }))
                    .help("How see-through the 3D model is")
            }
            if job.labelsFile != nil {
                Button {
                    viewer.toggleColours()
                } label: {
                    Label(viewer.showsColours ? "Show Without Colours" : "Show Colours",
                          systemImage: viewer.showsColours ? "circle.slash" : "paintpalette")
                        .frame(maxWidth: .infinity)
                }
                .help(viewer.showsColours ? "Show the slices as the plain scan, without the organs coloured in (⌥⌘C)"
                                          : "Colour the organs in on the slices again (⌥⌘C)")
                OpacitySlider(title: "Slice colours", value: Binding(get: { viewer.labelOpacity }, set: { viewer.setLabelOpacity($0) }))
                    .help("How strongly the organs are coloured in on the slices")
            }
            CameraButtons()
        } header: {
            Text("View")
        } footer: {
            Text(!viewer.showsMesh
                 ? "This result has no 3D model the app can show."
                 : "The 3D view shows the model; the slices show the scan with each organ in its colour from the model. Point at an organ to see its name at the bottom of the view; click one in the 3D model to find it in the list.")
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
    /// Scrolls the panel to an organ clicked in the 3D model.
    let scroller: ScrollViewProxy
    @State private var filter = ""
    /// The groups the user opened. Closed to start with, so the list fits; a search opens what it finds.
    @State private var expanded: Set<String> = []

    private var searchText: String { filter.trimmingCharacters(in: .whitespaces) }

    private var organsPlaceholder: String {
        switch viewer.status {
        case .ready: "The server found no organs in this scan."
        case .failed: "The results couldn't be shown."
        default: "Loading…"
        }
    }

    var body: some View {
        let groups = OrganGroup.grouping(viewer.organs)
        let shown = groups.compactMap { $0.filtered(by: searchText) }
        let shownOrgans = shown.flatMap(\.allOrgans)
        // How many organs each group has in all, to tell when a search shows only part of one.
        let sizes = Dictionary(uniqueKeysWithValues: (groups + groups.flatMap(\.subgroups)).map { ($0.id, $0.allOrgans.count) })
        Section {
            if viewer.organs.isEmpty {
                Text(organsPlaceholder)
                    .foregroundStyle(.secondary)
            } else {
                TextField("Find", text: $filter, prompt: Text("Find an organ or group"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                ForEach(shown) { group in
                    OrganGroupView(group: group, sizes: sizes, expanded: $expanded, searching: !searchText.isEmpty)
                }
                if shown.isEmpty {
                    Text("Nothing matches “\(filter)”.").foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack {
                Text("Organs (\(viewer.organs.count))")
                Spacer()
                if !shownOrgans.isEmpty {
                    // While searching, these act on what the search shows.
                    Group {
                        if viewer.canShow(shownOrgans) {
                            Button("Show All") { viewer.show(shownOrgans) }
                        }
                        if shownOrgans.contains(where: { !viewer.hiddenOrgans.contains($0.id) }) {
                            Button("Hide All") { viewer.setHidden(shownOrgans, true) }
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help(searchText.isEmpty ? "" : "Only the organs the search shows")
                }
            }
        } footer: {
            if !viewer.organs.isEmpty {
                let volumes = viewer.organs.contains { $0.millilitres != nil } ? " Volumes are as the server measured them." : ""
                Text((viewer.hidesOrgansIn3D
                     ? "Click an organ to move the crosshair to it. Untick an organ or group to hide it on the slices and in the 3D model. The sliders make organs see-through in the 3D model; a group's slider sets every organ in it. Right-click to show only one organ or group."
                     : "Click an organ to move the crosshair to it. Untick an organ or group to take its colour off the slices. This server doesn't say where each organ is in the 3D model, so the model always shows every organ, and only Model opacity fades it.") + volumes)
                    .font(.caption2)
            }
        }
        .onChange(of: viewer.loadedResult?.id) { filter = "" } // a new result starts unfiltered
        .onChange(of: viewer.organClicks) { reveal(viewer.selectedOrganID) }
    }

    /// Shows the organ clicked in the 3D model: opens its groups, ends a search that hides it, and scrolls to it.
    private func reveal(_ id: Int?) {
        guard let id else { return }
        let groups = OrganGroup.grouping(viewer.organs)
        expanded.formUnion(OrganGroup.path(to: id, in: groups))
        let shown = groups.compactMap { $0.filtered(by: searchText) }.flatMap(\.allOrgans)
        if !shown.contains(where: { $0.id == id }) { filter = "" }
        // Once the opened groups are laid out.
        DispatchQueue.main.async {
            withAnimation { scroller.scrollTo(OrganRow.rowID(id), anchor: .center) }
        }
    }
}

/// A group (or part of one) that folds open: its tick box and slider act on every organ in it.
private struct OrganGroupView: View {
    @Environment(ViewerController.self) private var viewer
    let group: OrganGroup
    /// Each group's size before the search, by id.
    let sizes: [String: Int]
    @Binding var expanded: Set<String>
    let searching: Bool

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { searching || expanded.contains(group.id) },
            set: { open in
                if open { expanded.insert(group.id) } else { expanded.remove(group.id) }
            })) {
            ForEach(group.subgroups) { part in
                OrganGroupView(group: part, sizes: sizes, expanded: $expanded, searching: searching)
            }
            ForEach(group.organs) { organ in
                OrganRow(organ: organ)
            }
        } label: {
            header
        }
    }

    private var header: some View {
        let organs = group.allOrgans
        // A search showing only part of the group: its tick box and slider would act on organs not shown.
        let whole = organs.count == sizes[group.id]
        return HStack(spacing: 8) {
            if whole {
                Toggle(sources: organs.map { organ in
                    Binding(get: { !viewer.hiddenOrgans.contains(organ.id) }, set: { viewer.setHidden(organ, !$0) })
                }, isOn: \.self) {
                    Text(group.name)
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help("Show or hide every organ in \(group.name)")
            }
            Text(group.name)
                .fontWeight(.medium)
                .lineLimit(1)
                .layoutPriority(3)
            Text("\(organs.count)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(2)
            Spacer(minLength: 4)
            if whole && viewer.hidesOrgansIn3D {
                GroupOpacitySlider(group: group)
                    .disabled(organs.allSatisfy { viewer.hiddenOrgans.contains($0.id) })
            }
        }
        .contextMenu {
            Button("Show Only \(group.name)") { viewer.showOnly(organs) }
            Button("Show All Organs") { viewer.show(viewer.organs) }
                .disabled(!viewer.canShow(viewer.organs))
            if viewer.hidesOrgansIn3D {
                Divider()
                Button("Make \(group.name) Solid") { viewer.setOpacity(organs, 1) }
                    .disabled(organs.allSatisfy { viewer.opacity(of: $0) >= 1 })
            }
        }
    }
}

/// A group's slider: moving it sets every organ in the group. "Mixed" while they differ.
private struct GroupOpacitySlider: View {
    @Environment(ViewerController.self) private var viewer
    let group: OrganGroup

    var body: some View {
        let organs = group.allOrgans
        let values = organs.map { viewer.opacity(of: $0) }
        let mixed = Set(values).count > 1
        let average = values.reduce(0, +) / Double(max(values.count, 1))
        OrganOpacitySlider(name: group.name, value: Binding(get: { average }, set: { viewer.setOpacity(organs, $0) }),
                           text: mixed ? "Mixed" : nil)
    }
}

/// The small slider on each organ and group row: how solid it is in the 3D model, with its percentage
/// (or `text` instead, such as "Mixed").
private struct OrganOpacitySlider: View {
    let name: String
    let value: Binding<Double>
    var text: String? = nil

    var body: some View {
        let percent = value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        HStack(spacing: 4) {
            Slider(value: value, in: 0...1) {
                Text("\(name) opacity")
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 44)
            Text(text ?? percent)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .trailing)
        }
        .help("How solid \(name) is in the 3D model: \(text ?? percent)")
    }
}

private struct OrganRow: View {
    @Environment(ViewerController.self) private var viewer
    let organ: Organ

    /// The row's id for scrolling to it.
    static func rowID(_ organID: Int) -> String { "organ-\(organID)" }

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
                    Text(organ.name)
                        .foregroundStyle(hidden ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let millilitres = organ.millilitres {
                        Text(Self.volume(millilitres))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Move the crosshair to \(organ.name)")
            if viewer.hidesOrgansIn3D {
                OrganOpacitySlider(name: organ.name, value: Binding(get: { viewer.opacity(of: organ) },
                                                                    set: { viewer.setOpacity([organ], $0) }))
                    .disabled(hidden)
            }
        }
        .contextMenu {
            Button("Show Only \(organ.name)") { viewer.showOnly([organ]) }
            Button("Show All Organs") { viewer.show(viewer.organs) }
                .disabled(!viewer.canShow(viewer.organs))
            if viewer.hidesOrgansIn3D {
                Button("Make \(organ.name) Solid") { viewer.setOpacity([organ], 1) }
                    .disabled(viewer.opacity(of: organ) >= 1)
            }
            Divider()
            Button("Go to \(organ.name)") { viewer.goTo(organ) }
        }
        // The organ picked in the list or clicked in the 3D model. (Rows inside a group ignore listRowBackground.)
        .background {
            if viewer.selectedOrganID == organ.id {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.accentColor.opacity(0.25))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
            }
        }
        .id(Self.rowID(organ.id))
    }

    /// The server's measurement: "1,520 mL", "4.2 mL", "< 0.1 mL"
    private static func volume(_ millilitres: Double) -> String {
        if millilitres < 0.05 { return "< 0.1 mL" }
        let digits = millilitres < 10 ? 1 : 0
        return millilitres.formatted(.number.precision(.fractionLength(digits))) + " mL"
    }
}
