import AppKit
import SwiftUI

/// Left column. Shows only scans the user opened this session ("Opened") and scans they
/// kept for quick access ("Recent scans"). Nothing on disk is listed automatically, and
/// nothing is copied: Recent scans only remembers where each scan is.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(RecentScans.self) private var recents
    @Environment(ServerJobs.self) private var serverJobs
    @State private var scanBeingRenamed: Scan?
    @State private var jobBeingRenamed: ServerJob?
    @State private var jobToDelete: ServerJob?
    @State private var newName = ""

    var body: some View {
        VStack(spacing: 0) {
            if model.openedScans.isEmpty && recents.scans.isEmpty && serverJobs.jobs.isEmpty {
                ContentUnavailableView {
                    Label("No scans yet", systemImage: "tray")
                } description: {
                    Text("Open a scan from this Mac. Add it to Recent scans to find it again quickly.")
                } actions: {
                    Button("Browse This Mac…") { model.showOpenPanel() }
                }
            } else {
                list
            }
            if let removed = model.removedJob {
                RemovedJobBanner(removed: removed)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            Divider()
            footer
        }
        .animation(.easeInOut(duration: 0.2), value: model.removedJob?.id)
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
            if !model.openedScans.isEmpty {
                Section {
                    ForEach(model.openedScans) { scan in
                        ScanRow(scan: scan, isMissing: false)
                            .tag(scan.id)
                            .contextMenu {
                                Button("Add to Recent Scans") { model.addToRecents(scan) }
                                Button("Close") { model.close(scan) }
                            }
                    }
                } header: {
                    Text("Opened")
                } footer: {
                    Text("These close when you quit the app.").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Section("Recent scans") {
                if recents.scans.isEmpty {
                    Text("Scans you add appear here, so you can reopen them quickly.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(recents.scans) { scan in
                    ScanRow(scan: scan, isMissing: recents.isMissing(scan.id))
                        .tag(scan.id)
                        .contextMenu {
                            Button("Show in Finder") { showInFinder(scan) }
                                .disabled(recents.isMissing(scan.id))
                            Button("Rename…") { newName = scan.name; scanBeingRenamed = scan }
                            Divider()
                            Button("Remove from Recent Scans") { model.removeFromRecents(scan) }
                        }
                }
            }
            if !serverJobs.jobs.isEmpty {
                Section("Server jobs") {
                    ForEach(serverJobs.jobs) { job in
                        // A finished job opens its results; the others can't be selected.
                        ServerJobRow(job: job)
                            .tag(job.id)
                            .selectionDisabled(!job.hasResults)
                            .contextMenu {
                                if case .uploading = job.state {
                                    Button("Stop Sending") { serverJobs.cancelUpload(job) }
                                } else {
                                    if job.state == .done && job.serverID != nil {
                                        Button("Rename…") { newName = job.displayName; jobBeingRenamed = job }
                                    }
                                    Divider()
                                    Button("Remove from List") { model.removeJob(job) }
                                        .help("The results stay on the server")
                                    if job.isOnServer {
                                        Button("Delete from Server…") { jobToDelete = job }
                                            .help("Deletes the job and all its results from the server")
                                    }
                                }
                            }
                    }
                }
            }
        }
        .onDeleteCommand {
            if let job = model.selectedJob {
                model.removeJob(job)
                return
            }
            guard let scan = model.selectedScan else { return }
            if scan.isRecent { model.removeFromRecents(scan) } else { model.close(scan) }
        }
    }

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
                    model.removeJob(job)
                } label: {
                    Label("Remove", systemImage: "minus.circle")
                }
                .help("Remove from the list. The results stay on the server.")
            } else if let scan = model.selectedScan {
                if scan.isRecent {
                    Button {
                        model.removeFromRecents(scan)
                    } label: {
                        Label("Remove", systemImage: "minus.circle")
                    }
                    .help("Remove from Recent scans. The scan's files are not touched.")
                } else {
                    Button {
                        model.close(scan)
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .help("Close this scan")
                    Button {
                        model.addToRecents(scan)
                    } label: {
                        Label("Add to Recent", systemImage: "clock.arrow.circlepath")
                    }
                    .help("Remember where this scan is so you can reopen it quickly. Nothing is copied.")
                }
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

/// Shown for a few seconds after a job is taken off the list, with Undo to put it back.
private struct RemovedJobBanner: View {
    @Environment(AppModel.self) private var model
    let removed: AppModel.RemovedJob

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "minus.circle")
                .foregroundStyle(.secondary)
            Text("Removed “\(removed.job.displayName)”")
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button("Undo") { model.undoRemoveJob() }
                .help("Put the job back in the list")
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5))
        .help("Taken off the list. Its results are still on the server.")
    }
}
