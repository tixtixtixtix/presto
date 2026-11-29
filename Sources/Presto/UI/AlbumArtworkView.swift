//
//  AlbumArtworkView.swift
//  Presto
//

@_weakLinked import DroppyKit
import SwiftUI

/// Rounded-square album artwork dynamically fetched from ShazamKit's
/// `SHMatchedMediaItem.artworkURL`, with a subtle `music.note` placeholder.
struct AlbumArtworkView: View {
    let url: URL?
    let side: CGFloat
    var cornerRadius: CGFloat = DroppyRadius.medium

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeInOut(duration: 0.2))) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    case .empty, .failure:
                        placeholder
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            AdaptiveColors.notchSurfaceCardFill
            Image(systemName: "music.note")
                .font(.system(size: side * 0.36, weight: .medium))
                .foregroundStyle(AdaptiveColors.notchSurfaceTertiaryText)
        }
    }
}
