//
//  MyScansView.swift
//
//
//  Created by Ng Xin Ning on 18/11/2026.
//

import SwiftUI

/// The patient's scans: only the ones opened by QR code or link on this phone, newest first.
struct MyScansView: View {
    let store: OpenedScansStore
    /// The open scan, if any; set from outside when a link opens a scan.
    @Binding var path: [OpenedScan]
    /// Switches to the Scan QR tab.
    var onScanQR: () -> Void = {}

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.scans.isEmpty {
                    ContentUnavailableView {
                        Label("No scans yet", systemImage: "cube")
                    } description: {
                        Text("When your doctor shows you a QR code for your scan, scan it here. Your scan is then saved on this phone.")
                    } actions: {
                        Button("Scan a QR code", action: onScanQR)
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        Section {
                            ForEach(store.scans) { scan in
                                NavigationLink(value: scan) {
                                    ScanRow(scan: scan)
                                }
                                .accessibilityHint("Opens your scan in 3D.")
                                .swipeActions {
                                        Button("Remove", role: .destructive) { store.remove(scan) }
                                    }
                            }
                        } footer: {
                            Text("Saved on this phone only. Swipe left to remove a scan.")
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .background(Theme.background)
            .navigationTitle("My scans")
            .navigationDestination(for: OpenedScan.self) { scan in
                GuidedViewerView(scan: scan) { name in store.updateName(of: scan.recordID, to: name) }
            }
        }
        #if DEBUG
        // Debug builds: -demoOpenScan YES opens the newest scan saved on this phone.
        .task {
            guard UserDefaults.standard.bool(forKey: "demoOpenScan") else { return }
            if path.isEmpty, let first = store.scans.first { path = [first] }
        }
        #endif
    }
}

/// One scan, in plain words.
private struct ScanRow: View {
    let scan: OpenedScan

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(scan.title)
                .font(.headline)
                .monospacedDigit()
            Text("Added \(scan.openedAt.formatted(.dateTime.day().month(.wide).year()))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Previews

#Preview("My scans, empty") {
    MyScansView(store: OpenedScansStore(defaults: nil), path: .constant([]))
        .patientStyle()
}
