//
//  ScanThumbnail.swift
//
//
//  Created by Ng Xin Ning on 24/11/2026.
//

import SwiftUI

/// A dark tile with a few dots in the study's structure colours, standing in for an image of the 3D model.
/// No image files. Lesion pink is left out: it's reserved for the 3D view. Grows with Dynamic Type.
struct ScanThumbnail: View {
    let studyModel: StudyModel?
    @ScaledMetric private var size: CGFloat

    init(studyModel: StudyModel?, size: CGFloat = 72) {
        self.studyModel = studyModel
        _size = ScaledMetric(wrappedValue: size, relativeTo: .headline)
    }

    private var colours: [String] {
        guard let studyModel else { return [] }
        let relevant = studyModel.structures.filter {
            $0.group != .lesions && studyModel.relevantStructureIDs.contains($0.id)
        }
        let others = studyModel.structures.filter { $0.group != .lesions && !relevant.contains($0) }
        return Array((relevant + others).prefix(4).map(\.colorHex))
    }

    var body: some View {
        let dot = size / 5
        RoundedRectangle(cornerRadius: Theme.Radius.button)
            .fill(Theme.viewerBackground)
            .frame(width: size, height: size)
            .overlay {
                if colours.isEmpty {
                    Image(systemName: "cube")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .environment(\.colorScheme, .dark)
                } else {
                    Grid(horizontalSpacing: dot / 2, verticalSpacing: dot / 2) {
                        ForEach(Array(stride(from: 0, to: colours.count, by: 2)), id: \.self) { start in
                            GridRow {
                                ForEach(colours[start..<min(start + 2, colours.count)], id: \.self) { hex in
                                    Circle()
                                        .fill(Color(hex: hex))
                                        .frame(width: dot, height: dot)
                                }
                            }
                        }
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

#Preview {
    HStack {
        ScanThumbnail(studyModel: MockDataService().studyModels.first)
        ScanThumbnail(studyModel: MockDataService().studyModels.first, size: 56)
        ScanThumbnail(studyModel: nil, size: 56)
    }
    .padding()
}
