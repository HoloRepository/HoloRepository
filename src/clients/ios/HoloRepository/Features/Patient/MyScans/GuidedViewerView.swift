//
//  GuidedViewerView.swift
//
//
//  Created by Ng Xin Ning on 21/11/2026.
//

import SwiftUI

/// The patient's simple 3D view of a scan they opened by QR code: dark background, the main organs first (bones and
/// muscles hidden until "Show more"), a plain-language card, and the name of whatever the patient taps.
/// No slices, volumes, opacity sliders or structure lists: those are clinician tools.
struct GuidedViewerView: View {
    let scan: OpenedScan
    /// Called with the server's current name for the scan, which may have changed since it was saved.
    var onName: ((String?) -> Void)? = nil

    private enum Phase: Equatable {
        case loading(String)
        case organs
        case wholeModel
        case failed(String)
    }

    @State private var bridge = ViewerBridge()
    @State private var phase: Phase = .loading("Getting your scan…")
    @State private var viewerModel: StudyViewerModel?
    @State private var isShowingMore = false
    /// The server's current name, once the record has been read.
    @State private var serverTitle: String?

    var body: some View {
        ZStack {
            Theme.viewerBackground
                .ignoresSafeArea()

            ModelWebView(bridge: bridge, accessibilityText: "3D picture of your scan")
                .ignoresSafeArea()
                .overlay { status }
                .safeAreaInset(edge: .top) { tappedCapsule(viewerModel?.tappedStructure) }
                .safeAreaInset(edge: .bottom) {
                    if isShowingModel { explanationCard(tapped: viewerModel?.tappedStructure) }
                }
        }
        // The viewer is always dark, whatever the phone's setting.
        .environment(\.colorScheme, .dark)
        .navigationTitle(serverTitle ?? scan.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.viewerBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Toggle(isOn: $isShowingMore) {
                    Label("Show more", systemImage: isShowingMore ? "eye.fill" : "eye")
                        .labelStyle(.titleAndIcon)
                }
                .toggleStyle(.button)
                .accessibilityLabel("Show more of your body")
                .accessibilityHint(isShowingMore ? "Now showing everything in the scan."
                                                 : "Now showing the main organs. Bones and muscles are hidden.")
                .disabled(viewerModel == nil || !isShowingModel)

                Spacer()

                Button {
                    bridge.resetView()
                } label: {
                    Label("Reset view", systemImage: "arrow.counterclockwise")
                        .labelStyle(.titleAndIcon)
                }
                .accessibilityLabel("Reset view")
                .accessibilityHint("Turns the picture back to the start.")
                .disabled(!isShowingModel)
            }
        }
        .toolbarColorScheme(.dark, for: .bottomBar)
        .onChange(of: isShowingMore) { _, showMore in
            if showMore { viewerModel?.showAll() } else { viewerModel?.showRelevant() }
        }
        .onChange(of: viewerModel?.tappedStructure?.patientName) { _, name in
            if let name {
                AccessibilityNotification.Announcement(name).post()
            }
        }
        .task { await load() }
    }

    private var isShowingModel: Bool {
        (phase == .organs || phase == .wholeModel) && bridge.loadedCaseID == scan.recordID && bridge.loadError == nil
    }

    // MARK: Status

    @ViewBuilder
    private var status: some View {
        if case .failed(let message) = phase {
            failure(message)
        } else if bridge.loadError != nil, phase == .organs || phase == .wholeModel {
            failure("Your phone couldn't draw the 3D picture.")
        } else if case .loading(let text) = phase {
            ProgressView(text)
        } else if bridge.loadedCaseID != scan.recordID {
            ProgressView("Getting your 3D picture ready…")
        }
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Can't show your scan", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try again") { Task { await load() } }
                .buttonStyle(.borderedProminent)
        }
        .background(Theme.viewerBackground)
    }

    // MARK: Overlays

    @ViewBuilder
    private func tappedCapsule(_ structure: Structure?) -> some View {
        Group {
            if let structure {
                Text(structure.patientName)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.vertical, Theme.Spacing.s)
                    .background(.ultraThinMaterial, in: Capsule())
                    .accessibilityLabel("You tapped: \(structure.patientName)")
                    .transition(.opacity)
            }
        }
        .padding(.top, Theme.Spacing.s)
        .padding(.horizontal, Theme.Spacing.m)
        .animation(.default, value: structure?.id)
    }

    private func explanationCard(tapped: Structure?) -> some View {
        let title = tapped?.patientName ?? "What you're looking at"
        let text: String
        if tapped != nil {
            text = "This part was found in your scan. Your doctor can tell you more about it."
        } else if phase == .wholeModel {
            text = "This is a 3D picture made from your scan."
        } else {
            text = isShowingMore
                ? "This is a 3D picture made from your scan, showing everything it found."
                : "This is a 3D picture made from your scan. It shows your main organs; tap Show more to see bones and muscles too."
        }
        let content = VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title)
                .font(.headline)
            Text(text)
                .font(.body)
            if tapped == nil {
                Text(phase == .wholeModel ? "Drag to turn it. Pinch to zoom."
                                          : "Drag to turn it. Pinch to zoom. Tap a part to see its name.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)

        // Short text sits as it is; very large text scrolls inside the card so the model stays visible.
        return ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .cardStyle()
        .frame(maxHeight: 260)
        .padding(Theme.Spacing.m)
    }

    // MARK: Loading

    private func load() async {
        phase = .loading("Getting your scan…")
        viewerModel = nil
        isShowingMore = false
        guard let url = HoloServerSettings.url(from: scan.serverAddress) else {
            phase = .failed("This scan's link isn't valid. Ask your doctor for a new QR code.")
            return
        }
        let client = HoloServerClient(baseURL: url)
        do {
            guard let record = try await client.record(id: scan.recordID) else {
                phase = .failed("This scan isn't available any more. Ask your doctor for a new QR code.")
                return
            }
            serverTitle = record.title
            onName?(record.name)
            let content = try await ServerScanLoader.load(record, using: client) {
                phase = .loading("Getting your 3D picture ready…")
            }
            switch content {
            case .organs(let organs):
                let model = StudyViewerModel(studyModel: organs.studyModel, region: "", bridge: bridge,
                                             showingRelevantOnly: true, meshNames: organs.meshNames,
                                             labelValues: organs.labelValues,
                                             texturedIDs: Set(organs.texturedIDs))
                viewerModel = model
                phase = .organs
                model.loadInViewer()
            case .wholeModel(let meshName):
                phase = .wholeModel
                bridge.loadServerMesh(caseID: record.id, meshName: meshName)
            }
        } catch is CancellationError {
            return
        } catch HoloServerError.unreachable {
            phase = .failed("We can't reach the hospital's computer right now. Check you're on the same Wi-Fi as your doctor's computer, then try again.")
        } catch HoloServerError.scanDeleted {
            phase = .failed("This scan has been deleted from the hospital's computer. Ask your doctor about it.")
        } catch HoloServerError.fileNotFound {
            phase = .failed("The 3D picture for this scan isn't available. Ask your doctor about it.")
        } catch {
            phase = .failed("Something went wrong getting your scan. Try again in a moment.")
        }
    }
}
