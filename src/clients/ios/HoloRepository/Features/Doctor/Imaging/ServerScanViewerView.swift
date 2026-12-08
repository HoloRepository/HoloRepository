//
//  ServerScanViewerView.swift
//
//
//  Created by Ng Xin Ning on 03/12/2026.
//

import SwiftUI

/// Full-screen dark 3D viewer for one server record. Downloads its coloured mesh and label map, splits the mesh into
/// organs (`ServerMeshSplitter`, as the Windows client does), then shows them with the usual Structures sheet and
/// tap-to-name. If the organs can't be separated, it shows the mesh as one whole model instead.
struct ServerScanViewerView: View {
    let record: APIRecord

    private enum Phase: Equatable {
        case downloading
        case separating
        case organs
        case wholeModel
        case failed(String)
    }

    @State private var bridge = ViewerBridge()
    @State private var phase: Phase = .downloading
    @State private var viewerModel: StudyViewerModel?
    @State private var isShowingStructures = false
    @State private var isShowingQR = false

    var body: some View {
        ZStack(alignment: .top) {
            Theme.viewerBackground
                .ignoresSafeArea()

            // Created straight away, so the page and NiiVue start while the files download.
            ModelWebView(bridge: bridge, accessibilityText: "3D model of server scan \(record.shortID)")
                .ignoresSafeArea()
                .overlay { status }

            header
        }
        // The viewer is always dark, whatever the phone's setting.
        .environment(\.colorScheme, .dark)
        .navigationTitle("3D viewer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.viewerBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingQR = true
                } label: {
                    Label("Show QR to patient", systemImage: "qrcode")
                }
                .accessibilityHint("Shows a QR code the patient can scan to open this scan on their phone.")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    isShowingStructures = true
                } label: {
                    Label("Structures", systemImage: "list.bullet")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(viewerModel == nil || !isShowing)
                Spacer()
                Button {
                    bridge.resetView()
                } label: {
                    Label("Reset view", systemImage: "arrow.counterclockwise")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(!isShowing)
            }
        }
        .toolbarColorScheme(.dark, for: .bottomBar)
        .sheet(isPresented: $isShowingStructures) {
            if let viewerModel {
                StructuresSheet(model: viewerModel)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    .presentationBackground(Theme.card)
            }
        }
        .sheet(isPresented: $isShowingQR) {
            ShowQRSheet(record: record)
        }
        .onChange(of: viewerModel?.tappedStructureName) { _, name in
            if let name {
                AccessibilityNotification.Announcement(name).post()
            }
        }
        .task { await load() }
    }

    private var isShowing: Bool {
        (phase == .organs || phase == .wholeModel) && bridge.loadedCaseID == record.id && bridge.loadError == nil
    }

    @ViewBuilder
    private var status: some View {
        if case .failed(let message) = phase {
            failure(message)
        } else if let error = bridge.loadError, phase == .organs || phase == .wholeModel {
            failure(error)
        } else if phase == .downloading {
            ProgressView("Downloading 3D model…")
        } else if phase == .separating {
            ProgressView("Separating organs…")
        } else if bridge.loadedCaseID != record.id {
            ProgressView("Loading 3D model…")
        }
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Can't show this scan", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try again") { Task { await load() } }
                .buttonStyle(.borderedProminent)
        }
        .background(Theme.viewerBackground)
    }

    private var header: some View {
        VStack(spacing: Theme.Spacing.s) {
            VStack(spacing: Theme.Spacing.xs) {
                Text(record.title)
                    .font(.headline)
                    .monospacedDigit()
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, Theme.Spacing.m)
            .accessibilityElement(children: .combine)

            if let name = viewerModel?.tappedStructureName {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, Theme.Spacing.xs)
                    .background(.ultraThinMaterial, in: Capsule())
                    .accessibilityLabel("Selected structure: \(name)")
                    .transition(.opacity)
            }
        }
        .padding(.top, Theme.Spacing.s)
        .animation(.default, value: viewerModel?.tappedStructureName)
    }

    private var subtitle: String {
        switch phase {
        case .organs:
            let count = viewerModel?.studyModel.structures.count ?? 0
            return "From the HoloRepository server · \(count) \(count == 1 ? "structure" : "structures")"
        case .wholeModel:
            return "From the HoloRepository server · whole model (organs couldn't be separated)"
        default:
            return "From the HoloRepository server"
        }
    }

    private func load() async {
        phase = .downloading
        viewerModel = nil
        guard let client = HoloServerSettings.client else {
            phase = .failed(HoloServerError.invalidAddress.localizedDescription)
            return
        }
        let meshName: String
        do {
            meshName = try await ServerFileCache.mesh(for: record, using: client)
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        phase = .separating
        let organs: ServerOrgans?
        do {
            organs = try await ServerFileCache.organs(for: record, meshName: meshName, using: client)
        } catch {
            // The whole mesh is already here, so show it rather than failing.
            print("ServerScanViewerView: couldn't separate organs: \(error)")
            organs = nil
        }

        if let organs {
            let model = StudyViewerModel(studyModel: organs.studyModel, region: "", bridge: bridge,
                                         meshNames: organs.meshNames)
            viewerModel = model
            phase = .organs
            model.loadInViewer()
        } else {
            phase = .wholeModel
            bridge.loadServerMesh(caseID: record.id, meshName: meshName)
        }
    }
}
