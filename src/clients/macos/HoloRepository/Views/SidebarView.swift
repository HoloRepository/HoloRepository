import AppKit
import SwiftUI

/// Left column. A scan the user opens stays under "Unsegmented Scans" until they remove it or it is
/// segmented; then it is only under "Segmented Scans" (the server jobs), so no scan is listed twice.
/// Nothing on disk is listed automatically, and nothing is copied: the app only remembers where each scan is.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(RecentScans.self) private var recents
    @Environment(ServerJobs.self) private var serverJobs
    @State private var scanBeingRenamed: Scan?
    @State private var jobBeingRenamed: ServerJob?
    @State private var jobToDelete: ServerJob?
    @State private var jobToForget: ServerJob?
    @State private var newName = ""

    private var onSeveralServers: Bool {
        guard let first = serverJobs.jobs.first?.server else { return false }
        return serverJobs.jobs.contains { !ServerClient.sameServer($0.server, first) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.unsegmentedScans.isEmpty && serverJobs.jobs.isEmpty {
                ContentUnavailableView {
                    Label("No scans yet", systemImage: "tray")
                } description: {
                    Text("Open a CT scan from this Mac, then segment it on the server to find its organs.")
                } actions: {
                    Button("Browse This Mac…") { model.showOpenPanel() }
                }
            } else {
                list
            }
            Divider()
            footer
        }
        .alert("Rename Scan", isPresented: Binding(get: { scanBeingRenamed != nil }, set: { if !$0 { scanBeingRenamed = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let scan = scanBeingRenamed { model.rename(scan, to: newName) }
                scanBeingRenamed = nil
            }
            Button("Cancel", role: .cancel) { scanBeingRenamed = nil }
        } message: {
            Text("Changes the name shown in the app. The scan's files are not renamed.")
        }
        .alert("Rename Job", isPresented: Binding(get: { jobBeingRenamed != nil }, set: { if !$0 { jobBeingRenamed = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let job = jobBeingRenamed { model.renameJob(job, to: newName) }
                jobBeingRenamed = nil
            }
            Button("Cancel", role: .cancel) { jobBeingRenamed = nil }
        } message: {
            Text("Renames the job on the server, so it has this name wherever it is shown. Up to \(ServerJobs.maxNameLength) characters.")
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
            }
            if !serverJobs.jobs.isEmpty {
                Section("Segmented Scans") {
                    ForEach(serverJobs.jobs) { job in
                        // A finished job opens its results; the others can't be selected.
                        ServerJobRow(job: job, showServer: onSeveralServers)
                            .tag(job.id)
                            .selectionDisabled(!job.hasResults)
                            .contextMenu {
                                if model.localScan(for: job) != nil {
                                    Button("Show Original Scan") { model.showOriginalScan(of: job) }
                                        .help("Show the scan as it is on this Mac, without the server")
                                    Divider()
                                }
                                if case .uploading = job.state {
                                    Button("Stop Sending") { remove(job) }
                                        .disabled(job.isFullySent)
                                        .help(job.isFullySent ? "The server already has the whole scan and is making the job" : "Stop sending this scan")
                                } else if job.isActive {
                                    Button("Remove from List…") { jobToForget = job }
                                        .help("Stop following this job, for a server that's gone for good. The server keeps it.")
                                } else {
                                    if job.state == .done && job.serverID != nil {
                                        Button("Rename…") { newName = job.displayName; jobBeingRenamed = job }
                                    }
                                    Divider()
                                    Button(job.serverID == nil ? "Remove from List" : "Delete from Server…") { remove(job) }
                                        .help("Deletes the job and all its results from the server")
                                }
                            }
                    }
                }
            }
        }
        .onDeleteCommand {
            if let job = model.selectedJob {
                remove(job)
                return
            }
            // Only a scan the list shows: one shown as the original of a job, or whose job just finished,
            // isn't in the list, and the key mustn't remove something the user can't see.
            guard let scan = model.selectedScan, unsegmentedIDs.contains(scan.id) else { return }
            model.removeFromRecents(scan)
        }
    }

    /// Removing a job deletes it from the server, after asking: the list only holds jobs the server
    /// has, so none is left there forgotten. A job the server never got just goes.
    private func remove(_ job: ServerJob) {
        if case .uploading = job.state {
            if !serverJobs.cancelUpload(job) {
                model.message = AppModel.UserMessage(title: "The scan has already been sent",
                                                     detail: "The server has the whole scan and is making the job. Stopping now would leave the job on the server without this Mac knowing. It can be deleted once it's done.")
            }
        } else if job.serverID == nil {
            model.dropJob(job)
        } else if job.isActive {
            jobToForget = job
        } else {
            jobToDelete = job
        }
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

            Spacer()

            if let job = model.selectedJob {
                Button {
                    remove(job)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .help("Delete the job and its results from the server")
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
