import Foundation
import SwiftUI
import UIKit

/// The card determines layout; downloaded images only draw inside its bounds.
/// This keeps wide YouTube thumbnails from supplying an oversized ideal width.
struct MusicArtwork: View {
    let url: URL?
    var localURL: URL? = nil
    var symbol = "music.note"

    private var offlineImage: UIImage? {
        let candidate = localURL ?? (url?.isFileURL == true ? url : nil)
        guard let candidate else { return nil }
        return UIImage(contentsOfFile: candidate.path)
    }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                GeometryReader { bounds in
                    Group {
                        if let local = offlineImage {
                            Image(uiImage: local).resizable().scaledToFill()
                        } else {
                            AsyncImage(url: url) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill()
                                } else {
                                    placeholder(width: bounds.size.width)
                                }
                            }
                        }
                    }
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .clipped()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }

    private func placeholder(width: CGFloat) -> some View {
        LinearGradient(colors: [HomePalette.coral, HomePalette.artworkBase], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: min(width * 0.35, 54)))
                    .foregroundStyle(.white.opacity(0.75))
            }
    }
}
