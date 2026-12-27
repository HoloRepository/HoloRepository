import AppKit
import SwiftUI

/// Left column. A scan the user opens stays under "Unsegmented Scans" until they remove it or it is
/// segmented; then it is only under "Segmented Scans" (the server jobs), so no scan is listed twice.
/// Nothing on disk is listed automatically, and nothing is copied: the app only remembers where each scan is.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(RecentScans.self) private var recents
    @Environment(ServerJobs.self) private var serverJobs
    @Environment(ServerStatus.self) private var serverStatus
    @Environment(\.openWindow) private var openWindow
    @State private var scanBeingRenamed: Scan?
    @State private var jobBeingRenamed: ServerJob?
    @State private var jobToDelete: ServerJob?
    @State private var jobToRemove: ServerJob?
    @State private var jobToForget: ServerJob?
    @State private var jobToStop: ServerJob?
    @State private var newName = ""

    private var onSeveralServers: Bool {
        guard let first = serverJobs.jobs.first?.server else { return false }
        return serverJobs.jobs.contains { !ServerClient.sameServer($0.server, first) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Always the list, even when empty (its two headings say "None"): it fills the column, so the rows
            // below stay at the bottom. The middle of the window says how to start.
            list
            Divider()
            footer
            Divider()
            serverRow
        }
        .alert("Rename Scan", isPresented: Binding(get: { scanBeingRenamed != nil }, set: { if !$0 { scanBeingRenamed = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let scan = scanBeingRenamed { model.rename(scan, to: newName) }
                scanBeingRenamed = nil
            }
            Button("Cancel", role: .cancel) { scanBeingRenamed = nil }
        } message: {
            Text("Changes the name shown in the app, and on the server for a job it was sent in. The scan's files are not renamed. Up to \(ServerJobs.maxNameLength) characters.")
        }
        .alert("Rename Job", isPresented: Binding(get: { jobBeingRenamed != nil }, set: { if !$0 { jobBeingRenamed = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let job = jobBeingRenamed { model.renameJob(job, to: newName) }
                jobBeingRenamed = nil
            }
            Button("Cancel", role: .cancel) { jobBeingRenamed = nil }
        } message: {
            Text(jobBeingRenamed.map(Self.renameMessage) ?? "")
        }
        .alert("Couldn't delete the job from the server",
               isPresented: Binding(get: { model.undeletedJob != nil }, set: { if !$0 { model.undeletedJob = nil } }),
               presenting: model.undeletedJob) { undeleted in
            Button("Remove from List") { model.dropJob(undeleted.job) }
            Button("Cancel", role: .cancel) {}
        } message: { undeleted in
            Text("\(undeleted.reason)\n\nYou can remove it from this Mac's list instead. If the server still has it, it stays there.")
        }
        .confirmationDialog(
            "Remove “\(jobToForget?.displayName ?? "")” from the list?",
            isPresented: Binding(get: { jobToForget != nil }, set: { if !$0 { jobToForget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove from List", role: .destructive) {
                if let job = jobToForget { model.dropJob(job) }
                jobToForget = nil
            }
            Button("Cancel", role: .cancel) { jobToForget = nil }
        } message: {
            Text("The server is still working on it, and this Mac will no longer follow it or show its results. Do this only if the server is gone for good: if it's still running, it keeps the job and its results.")
        }
        .confirmationDialog(
            "Stop sending “\(jobToStop?.displayName ?? "")”?",
            isPresented: Binding(get: { jobToStop != nil }, set: { if !$0 { jobToStop = nil } }),
            titleVisibility: .visible
        ) {
            Button("Stop Sending", role: .destructive) {
                if let job = jobToStop { remove(job) }
                jobToStop = nil
            }
            Button("Keep Sending", role: .cancel) { jobToStop = nil }
        } message: {
            Text("The scan isn't sent to the server, and the job is taken off the list.")
        }
        .confirmationDialog(
            "Remove “\(jobToRemove?.displayName ?? "")”?",
            isPresented: Binding(get: { jobToRemove != nil }, set: { if !$0 { jobToRemove = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove from List") {
                if let job = jobToRemove { model.dropJob(job) }
                jobToRemove = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Delete from Server…") {
                // Its confirmation belongs to the list, not to this view, so it opens as this dialog closes.
                jobToDelete = jobToRemove
                jobToRemove = nil
            }
            Button("Cancel", role: .cancel) { jobToRemove = nil }
        } message: {
            Text(Self.removeDialogMessage)
        }
    }

    private var list: some View {
        List(selection: Binding(get: { model.selectedID }, set: { model.select($0) })) {
            let unsegmented = model.unsegmentedScans
            Section("Unsegmented Scans") {
                if unsegmented.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
                ForEach(unsegmented) { scan in
                    ScanRow(scan: scan, isMissing: recents.isMissing(scan.id))
                        .tag(scan.id)
                        .contextMenu {
                            Button("Show in Finder") { showInFinder(scan) }
                                .disabled(recents.isMissing(scan.id))
                            Button("Rename…") { newName = scan.name; scanBeingRenamed = scan }
                            Divider()
                            Button("Remove from List") { model.removeFromRecents(scan) }
                        }
                }
                // Dragging changes the order, which is saved. Only within this section: each has its own list.
                .onMove { model.moveUnsegmentedScans(fromOffsets: $0, toOffset: $1) }
            }
            Section("Segmented Scans") {
                if serverJobs.jobs.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
                ForEach(serverJobs.jobs) { job in
                    // A finished job opens its results. The others can be selected too, so the Delete key and
                    // the button below reach them without a mouse.
                    ServerJobRow(job: job, showServer: onSeveralServers)
                        .tag(job.id)
                        .contextMenu {
                            if model.localScan(for: job) != nil {
                                Button("Show Original Scan") { model.showOriginalScan(of: job) }
                                    .help("Show the scan as it is on this Mac, without the server")
                                Divider()
                            }
                            Button("Rename…") { newName = job.displayName; jobBeingRenamed = job }
                            Divider()
                            switch Self.removal(of: job) {
                            case .stopSending:
                                Button("Stop Sending") { remove(job) }
                                    .disabled(job.isFullySent)
                                    .help(Self.removeHelp(job))
                            case .askToForget:
                                Button("Remove from List…") { jobToForget = job }
                                    .help(Self.removeHelp(job))
                            case .removeFromList:
                                Button("Remove from List") { remove(job) }
                                    .help(Self.removeHelp(job))
                            case .askHow:
                                // In a menu, the two ways are shown as they are, rather than asked about.
                                Button("Remove from List") { model.dropJob(job) }
                                    .help("Take this job off this Mac's list. The server keeps it, and Browse Server… brings it back.")
                                Button("Delete from Server…") { jobToDelete = job }
                                    .help("Deletes the job and all its results from the server, for everyone")
                            case .askToDelete:
                                Button("Delete from Server…") { remove(job) }
                                    .help(Self.removeHelp(job))
                            }
                        }
                }
                .onMove { serverJobs.move(fromOffsets: $0, toOffset: $1) }
            }
        }
        .onDeleteCommand {
            if let job = model.selectedJob {
                // A key pressed by mistake mustn't stop an upload: asks first (Stop Sending in the menu doesn't).
                if case .uploading = job.state, !job.isFullySent { jobToStop = job } else { remove(job) }
                return
            }
            // Only a scan the list shows: one shown as the original of a job, or whose job just finished,
            // isn't in the list, and the key mustn't remove something the user can't see.
            guard let scan = model.selectedScan, unsegmentedIDs.contains(scan.id) else { return }
            model.removeFromRecents(scan)
        }
        // Here rather than with the other dialogs, on the sidebar as a whole: "Delete from Server…" in the Remove
        // dialog opens it, and a view shows one dialog at a time, so one opened from another on the same view can be lost.
        .confirmationDialog(
            "Delete “\(jobToDelete?.displayName ?? "")” from the server?",
            isPresented: Binding(get: { jobToDelete != nil }, set: { if !$0 { jobToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete from Server", role: .destructive) {
                if let job = jobToDelete { model.deleteJobFromServer(job) }
                jobToDelete = nil
            }
            Button("Cancel", role: .cancel) { jobToDelete = nil }
        } message: {
            Text("The server deletes the scan it was sent and all its results. This can't be undone. Your own copy of the scan on this Mac isn't touched.")
        }
    }

    /// What removing a job does (the Delete key, the button below and the menu).
    enum Removal: Equatable {
        /// Stops the upload.
        case stopSending
        /// Asks before no longer following a job the server is working on.
        case askToForget
        /// Takes it off the list straight away: the server never got it, or it is someone else's job, which only
        /// Browse Server… brings back and which isn't this Mac's to delete.
        case removeFromList
        /// Asks whether to remove it from the list only, or delete it from the server too.
        case askHow
        /// Asks before deleting a failed job from the server.
        case askToDelete
    }

    static func removal(of job: ServerJob) -> Removal {
        if case .uploading = job.state { return .stopSending }
        if job.serverID == nil || job.addedFromServer == true { return .removeFromList }
        if job.isActive { return .askToForget }
        return job.state == .done ? .askHow : .askToDelete
    }

    private func remove(_ job: ServerJob) {
        switch Self.removal(of: job) {
        case .stopSending:
            if !serverJobs.cancelUpload(job) {
                model.message = AppModel.UserMessage(title: "The scan has already been sent",
                                                     detail: "The server has the whole scan and is making the job. Stopping now would leave the job on the server without this Mac knowing. It can be deleted once it's done.")
            }
        case .removeFromList: model.dropJob(job)
        case .askToForget: jobToForget = job
        case .askHow: jobToRemove = job
        case .askToDelete: jobToDelete = job
        }
    }

    /// What the dialog asking how to remove a finished job says, with its buttons named as they are.
    static let removeDialogMessage = "Remove from List only takes it off this Mac's list: the server keeps it, and Browse Server… can bring it back. Delete from Server… deletes it and its results on the server, for everyone."

    /// What removing a job does, for its tooltip.
    static func removeHelp(_ job: ServerJob) -> String {
        if case .uploading = job.state { return job.isFullySent ? "The server already has the whole scan and is making the job" : "Stop sending this scan" }
        if job.isActive { return "Stop following this job, for a server that's gone for good. The server keeps it." }
        if job.addedFromServer == true { return "Take this job off this Mac's list. The server keeps it, and Browse Server… brings it back." }
        if job.state == .done { return "Take this job off this Mac's list, or delete it from the server" }
        if job.serverID != nil { return "Deletes the job and all its results from the server" }
        if job.replyLost == true {
            return "Take this job off the list. The server may still have it: check Browse Server… before sending the scan again."
        }
        return "Take this job off the list. The server never got it."
    }

    /// The footer button's title for removing a job, which says what it does.
    static func removeTitle(_ job: ServerJob) -> String {
        switch removal(of: job) {
        case .stopSending: "Stop Sending"
        case .askToForget, .askHow: "Remove…" // asks first
        case .removeFromList: "Remove"
        case .askToDelete: "Delete"
        }
    }

    /// What the Rename Job sheet says renaming this job does.
    static func renameMessage(for job: ServerJob) -> String {
        let says = if job.addedFromServer == true {
            "This renames it on the server for everyone."
        } else {
            switch job.state {
            case .done: "Renames the job on the server and its scan on this Mac, so it has this name wherever it is shown. The scan's files are not renamed."
            case .failed: "Renames the job and its scan in this app only: the server renames only finished jobs, and this one failed. The scan's files are not renamed."
            case .uploading, .inQueue, .inProgress: "Renames the job and its scan now, and on the server once the job is done. The scan's files are not renamed."
            }
        }
        return says + " Up to \(ServerJobs.maxNameLength) characters."
    }

    private var unsegmentedIDs: Set<Scan.ID> { Set(model.unsegmentedScans.map(\.id)) }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                model.showOpenPanel()
            } label: {
                Label("Open…", systemImage: "plus")
            }
            .help("Open a scan from this Mac")
            .disabled(!model.canImport)

            Spacer()

            if let job = model.selectedJob {
                Button {
                    remove(job)
                } label: {
                    Label(Self.removeTitle(job), systemImage: Self.removal(of: job) == .askToDelete ? "trash" : "minus.circle")
                }
                .help(Self.removeHelp(job))
                .disabled(job.isFullySent)
            } else if let scan = model.selectedScan, unsegmentedIDs.contains(scan.id) {
                Button {
                    model.removeFromRecents(scan)
                } label: {
                    Label("Remove", systemImage: "minus.circle")
                }
                .help("Remove from Unsegmented Scans. The scan's files are not touched.")
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .overlay(alignment: .top) {
            if model.isImporting {
                ProgressView().progressViewStyle(.linear).controlSize(.mini)
            }
        }
    }

    /// The server this Mac talks to, with a dot for whether it answers. Clicking it opens Settings.
    private var serverRow: some View {
        HStack(spacing: 8) {
            SettingsLink {
                HStack(spacing: 6) {
                    Circle().fill(statusColour).frame(width: 8, height: 8)
                    Text(serverStatus.serverName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(statusHelp)
            // On the link itself, so VoiceOver still reads it as a button that opens Settings.
            .accessibilityLabel("Server \(serverStatus.serverName)")
            .accessibilityValue(Self.spokenStatus(serverStatus.state))
            Spacer()
            Button("Browse Server…") { openWindow(id: ServerBrowserView.windowID) }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("See every finished job on the server, including ones sent from other computers (⇧⌘B)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var statusColour: Color {
        switch serverStatus.state {
        case .connected: .green
        case .unreachable: .orange
        case .checking: .secondary
        }
    }

    /// What VoiceOver says about the server. A reason that already says the server can't be reached isn't
    /// said twice.
    static func spokenStatus(_ state: ServerStatus.State) -> String {
        switch state {
        case .connected: "Connected"
        case .checking: "Checking"
        case .unreachable(let reason): reason.hasPrefix("Can't reach the server") ? reason : "Can't reach the server: \(reason)"
        }
    }

    private var statusHelp: String {
        switch serverStatus.state {
        case .connected: "Connected to \(serverStatus.serverName)"
        case .checking: "Checking \(serverStatus.serverName)…"
        case .unreachable(let reason): reason
        }
    }

    private func showInFinder(_ scan: Scan) {
        NSWorkspace.shared.activateFileViewerSelecting(Array(scan.imageFiles.prefix(1)))
    }
}

private struct ScanRow: View {
    let scan: Scan
    let isMissing: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isMissing ? "exclamationmark.triangle" : scan.symbol)
                .foregroundStyle(isMissing ? Color.orange : Color.accentColor)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(scan.name).lineLimit(1)
                HStack(spacing: 4) {
                    if isMissing {
                        Text("File not found")
                    } else {
                        Text(scan.format.title)
                        Text("·")
                        Text(scan.summary).lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(isMissing ? Color.orange : .secondary)
            }
        }
        .padding(.vertical, 2)
        .opacity(isMissing ? 0.7 : 1)
        .help(isMissing ? "The files have been moved, renamed or deleted, or their drive isn't connected." : (scan.imageFiles.first?.deletingLastPathComponent().path ?? ""))
    }
}
