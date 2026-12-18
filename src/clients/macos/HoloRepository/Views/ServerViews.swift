import SwiftUI

/// Where the server address is kept (UserDefaults).
enum ServerSettings {
    static let addressKey = "serverAddress"
}

// MARK: - Settings window

/// App ▸ Settings…: the server's address, with a connection test.
struct ServerSettingsView: View {
    @AppStorage(ServerSettings.addressKey) private var address = ServerClient.defaultAddress
    @Environment(ServerStatus.self) private var serverStatus
    @State private var check: ConnectionCheck = .notChecked
    /// The address `check` is about.
    @State private var checkedAddress = ""

    var body: some View {
        Form {
            Section {
                TextField("Server address", text: $address, prompt: Text(ServerClient.defaultAddress))
                    .onChange(of: address) {
                        // Editing the address makes the last result out of date. "Use This Mac"
                        // changes it too, but has already started a check for the new address.
                        if address != checkedAddress { check = .notChecked }
                    }
                    .onSubmit(test)
                HStack {
                    Button("Test Connection", action: test)
                        .disabled(check == .checking)
                    Spacer()
                    Button("Use This Mac") { address = ServerClient.defaultAddress; test() }
                        .help("The address of a server running on this Mac (\(ServerClient.defaultAddress))")
                }
                if check != .notChecked {
                    ConnectionCheckLabel(check: check)
                }
            } header: {
                Text("HoloRepository server")
            } footer: {
                Text("Scans are sent here only when you choose Segment on Server. Over plain http, only a server on this Mac or the local network can be used; otherwise use an https address.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func test() {
        checkedAddress = address
        guard let client = ServerClient(address: address) else {
            check = .failed("That isn't a valid address. Try something like \(ServerClient.defaultAddress).")
            return
        }
        check = .checking
        let tested = address
        Task {
            let result: ConnectionCheck
            do {
                try await client.checkConnection()
                result = .ok
            } catch {
                result = .failed(error.localizedDescription)
            }
            guard address == tested else { return } // the address may have been edited meanwhile
            check = result
            // The sidebar's dot says the same, rather than still checking or showing an older answer.
            switch result {
            case .ok: serverStatus.record(.connected, for: tested)
            case .failed(let why): serverStatus.record(.unreachable(why), for: tested)
            case .notChecked, .checking: break
            }
        }
    }
}

enum ConnectionCheck: Equatable {
    case notChecked, checking, ok
    case failed(String)
}

struct ConnectionCheckLabel: View {
    let check: ConnectionCheck

    var body: some View {
        switch check {
        case .notChecked:
            EmptyView()
        case .checking:
            ProgressView().controlSize(.small)
        case .ok:
            Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Sending a scan

/// Confirms sending a scan to the server, with the optional add-ons.
struct SendToServerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ServerSettings.addressKey) private var address = ServerClient.defaultAddress
    @State private var addons: Set<ServerClient.Addon> = []
    @State private var check: ConnectionCheck = .notChecked
    let scan: Scan

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Segment on Server").font(.title2.weight(.semibold))
            Text("The server finds the organs in “\(scan.name)” and builds 3D models of them. This takes a few minutes; you can keep working meanwhile.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                LabeledContent("Server") {
                    HStack {
                        Text(address).textSelection(.enabled)
                        SettingsLink { Text("Change…") }
                    }
                }
                LabeledContent("Status") {
                    HStack(alignment: .firstTextBaseline) {
                        ConnectionCheckLabel(check: check)
                        if case .failed = check {
                            Button("Try Again") { Task { await testConnection() } }
                        }
                    }
                    // As tall as the rows with buttons, so the sheet doesn't jump when "Try Again"
                    // appears, and the rows stay evenly spaced.
                    .frame(minHeight: 22)
                }
                LabeledContent("Model", value: ServerJobs.modelTitle)
                LabeledContent("Also find") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(ServerClient.Addon.Group.allCases, id: \.self) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(group.title).font(.subheadline.weight(.semibold))
                                ForEach(ServerClient.Addon.allCases.filter { $0.group == group }) { addon in
                                    Toggle(addon.needsLicence ? "\(addon.title) *" : addon.title, isOn: Binding(
                                        get: { addons.contains(addon) },
                                        set: { if $0 { addons.insert(addon) } else { addons.remove(addon) } }))
                                        .help(addon.help)
                                }
                            }
                        }
                        Text("* Needs a TotalSegmentator licence on the server. Without one it's skipped.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 6)
            }
            .formStyle(.columns)

            Label(privacyNote, systemImage: "lock.shield")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Send to Server") { send() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(check != .ok)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task(id: address) { await testConnection() }
    }

    private var privacyNote: String {
        let what = scan.format == .dicom ? "Its \(scan.imageFiles.count) DICOM files are sent, with their headers, which can include the patient's details."
                                         : "Its NIfTI file is sent."
        return "The scan goes to this server only. \(what) The server keeps the scan and its results."
    }

    private func testConnection() async {
        guard let client = ServerClient(address: address) else {
            check = .failed("Set a valid server address in Settings.")
            return
        }
        check = .checking
        let tested = address
        let result: ConnectionCheck
        do {
            try await client.checkConnection()
            result = .ok
        } catch {
            result = .failed(error.localizedDescription)
        }
        // A check replaced by a newer one (the address changed) must not overwrite its result.
        if !Task.isCancelled && address == tested { check = result }
    }

    private func send() {
        guard let client = ServerClient(address: address) else { return }
        dismiss()
        model.send(scan, to: client, addons: ServerClient.Addon.allCases.filter(addons.contains))
    }
}

// MARK: - Sidebar rows

/// A job in the sidebar's "Segmented Scans" section.
struct ServerJobRow: View {
    let job: ServerJob
    /// Jobs are on more than one server: say which one this is on, as the same scan may be on each.
    var showServer = false

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.displayName).lineLimit(1)
                Group {
                    if job.isActive {
                        // Updated every second, so the time left counts down between status checks.
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(statusText(now: context.date))
                        }
                    } else {
                        Text(statusText(now: .now))
                    }
                }
                .lineLimit(2)
                .font(.caption)
                .foregroundStyle(statusColor)
            }
        }
        .padding(.vertical, 2)
        .help(helpText)
    }

    @ViewBuilder private var icon: some View {
        switch job.state {
        case .uploading(let progress):
            ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
        case .inQueue, .inProgress:
            ProgressView().controlSize(.small)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private var statusColor: Color {
        switch job.state {
        case .failed: .orange
        default: job.problem != nil && job.isActive ? .orange : .secondary
        }
    }

    func statusText(now: Date) -> String {
        // The full reason is in the tooltip; the row stays short.
        if job.problem != nil && job.isActive { return "Can't check on this job right now. Trying again…" }
        switch job.state {
        case .uploading(let progress):
            // The server reads the whole scan before it answers, which takes a moment for a big one.
            if progress >= 1 { return "Sent · the server is checking the scan…" }
            return progress > 0 ? "Sending… \(Int((progress * 100).rounded()))%" : "Preparing…"
        case .inQueue:
            let ahead = job.jobsAhead.flatMap { $0 == 0 ? nil : $0 == 1 ? "1 job ahead" : "\($0) jobs ahead" }
            return ["Waiting in queue", ahead, timeLeft(now: now)].compactMap { $0 }.joined(separator: " · ")
        case .inProgress:
            return ["Segmenting", timeLeft(now: now)].compactMap { $0 }.joined(separator: " · ")
        case .done:
            let server = showServer ? (job.server.host(percentEncoded: false) ?? job.server.absoluteString) + " · " : ""
            if job.addedFromServer == true { return "Done · " + server + "added from the server" }
            return "Done · " + server + "sent " + Self.finishedFormat.string(from: job.sentAt)
        case .failed(let message):
            return message
        }
    }

    /// "about 3 min left", counted down from the server's last estimate.
    private func timeLeft(now: Date) -> String? {
        guard let left = job.secondsLeft(at: now) else { return nil }
        if left < 60 { return "under a minute left" }
        let minutes = Int((left / 60).rounded())
        return "about \(minutes) min left"
    }

    private var helpText: String {
        var parts = [job.addedFromServer == true ? "Added from the server at \(job.server.absoluteString)"
                                                 : "Sent \(job.sentAt.formatted(date: .abbreviated, time: .shortened)) to \(job.server.absoluteString)"]
        if job.displayName != job.scanName { parts.insert("Scan: \(job.scanName)", at: 0) }
        if let problem = job.problem, job.isActive { parts.append(problem) }
        if !job.addons.isEmpty { parts.append("Also finding: " + job.addonList) }
        if job.hasResults {
            parts.append("Select to see the organs the server found")
        } else if job.state == .done {
            parts.append("The server's list of results couldn't be read yet. The app keeps trying.")
        }
        return parts.joined(separator: "\n")
    }

    private static let finishedFormat: DateFormatter = {
        let format = DateFormatter()
        format.dateStyle = .short
        format.timeStyle = .short
        format.doesRelativeDateFormatting = true
        return format
    }()
}
