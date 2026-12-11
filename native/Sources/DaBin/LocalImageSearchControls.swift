import SwiftUI

@MainActor struct LocalImageSearchControls: View {
    @ObservedObject var service: LocalImageSearchController
    @State private var explainsSetup = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "photo.badge.magnifyingglass").accessibilityHidden(true)
                if service.downloading {
                    ProgressView(value: Double(service.downloadedBytes), total: Double(LocalImageModel.downloadBytes))
                        .frame(maxWidth: 120)
                    Text("Downloading image model…")
                    Button("Cancel") { service.cancelDownload() }
                } else if service.ready {
                    Toggle("Search image contents", isOn: Binding(get: { service.enabled }, set: { service.setEnabled($0) }))
                        .toggleStyle(.checkbox).accessibilityIdentifier("search-image-enabled")
                    if service.pending > 0 { Text("\(service.pending) images to check").foregroundStyle(Palette.muted) }
                    if service.paused { Text("Indexing paused to save power").foregroundStyle(Palette.muted) }
                    Menu {
                        Button("Rebuild image index") { Task { await service.rebuildIndex() } }
                        Button("Remove model and image index") { Task { await service.removeModel() } }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton)
                        .buttonStyle(DaBinActionButtonStyle(iconOnly: true, compact: true, toolbar: true))
                        .fixedSize().accessibilityLabel("Image search options")
                } else {
                    Button("Find images by what’s in them") { explainsSetup.toggle() }.buttonStyle(DaBinActionButtonStyle(compact: true, toolbar: true))
                        .accessibilityIdentifier("search-image-setup")
                }
                Spacer(minLength: 0)
            }
            if explainsSetup && !service.ready && !service.downloading {
                Text("Download a 169 MB model once. Saved images and searches stay on this Mac. Image indexing runs while Search is open and pauses in Low Power Mode. Videos are excluded.")
                    .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Download & enable") { service.setup() }.accessibilityIdentifier("search-image-download")
                    Link("Model & license", destination: URL(string: "https://github.com/RoeyAsterix/DaBin/releases/tag/local-image-search-v1")!)
                    Button("Later") { explainsSetup = false }.buttonStyle(.link).accessibilityIdentifier("search-image-later")
                }
            }
            if service.enabled, !service.matchedQuery.isEmpty {
                Text("Up to 40 visual matches, ranked by similarity.")
                    .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let error = service.error {
                HStack { Text(error).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    if !service.downloading {
                        Button("Retry") { if service.ready { service.retry() } else { service.setup() } }
                    }
                }.accessibilityIdentifier("search-image-error")
            }
            if service.failedImages > 0 {
                Text("\(service.failedImages) saved images could not be read. Text search still includes their available text.")
                    .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.daBinFont(11).padding(.horizontal, 12).padding(.vertical, 5)
            .accessibilityElement(children: .contain).accessibilityLabel("Local image search")
    }
}
