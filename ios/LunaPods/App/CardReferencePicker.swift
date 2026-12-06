import SwiftUI

struct CardReferencePicker: View {
    @ObservedObject var model: TrackingViewModel
    let onSelect: (ReferenceMedia) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var media = CameraCardMedia()
    @State private var transfer: Task<Void, Never>?
    @State private var selectedID: String?
    @State private var message = ""
    private var connected: Bool { model.lunaState == .connected && model.controlTarget == .lunaDirect }

    var body: some View {
        NavigationStack {
            List {
                if !connected { Text("Connect to Luna to browse its SD card.") }
                if !message.isEmpty { Text(message) }
                if connected && media.files.isEmpty { Text(media.message.isEmpty ? "Reading the SD card…" : media.message) }
                ForEach(media.files) { item in
                    Button { select(item) } label: {
                        HStack {
                            Group {
                                if let image = media.thumbnails[item.id] { Image(uiImage: image).resizable().scaledToFill() }
                                else { Image(systemName: item.isVideo ? "film" : "photo") }
                            }.frame(width: 60, height: 44).clipped()
                            VStack(alignment: .leading) {
                                Text(item.filename).lineLimit(1)
                                if let bytes = item.size { Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if selectedID == item.id { ProgressView() }
                        }
                    }.disabled(transfer != nil || !connected)
                        .onAppear { media.setVisible(item, visible: true, model: model) }
                        .onDisappear { media.setVisible(item, visible: false, model: model) }
                }
            }.navigationTitle("Luna SD card")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if let transfer { transfer.cancel() } else { dismiss() } } } }
            .interactiveDismissDisabled(transfer != nil)
            .task(id: connected) { if connected { await media.refresh(model: model) } }
            .onDisappear { transfer?.cancel(); media.cancelObsoleteThumbnails() }
        }
    }

    private func select(_ item: CameraCardItem) {
        guard transfer == nil, connected else { return }
        selectedID = item.id
        transfer = Task {
            defer { transfer = nil; selectedID = nil; media.resumeThumbnails(model: model) }
            do {
                await media.finishThumbnailRequests()
                try Task.checkCancellation()
                if !item.isVideo {
                    let jpeg: Data
                    if let cached = media.thumbnails[item.id]?.jpegData(compressionQuality: 0.95) { jpeg = cached }
                    else {
                        let raw = try await model.cardRequest(11, CameraCardWire.extraRequestBody(path: item.uri))
                        let pixels = try await Task.detached { try CameraCardWire.thumbnailPixels(raw) }.value
                        guard let data = try CameraCardWire.thumbnailImage(pixels).jpegData(compressionQuality: 0.95) else { throw CameraCardError.invalidResponse }
                        jpeg = data
                    }
                    try Task.checkCancellation()
                    onSelect(.photo(jpeg))
                } else {
                    message = "Reading the selected video…"
                    let url = try await CameraCardMedia.downloadWithCameraAccess(item: item, model: model)
                    let movie = ReferenceMovie(url: url, name: item.filename)
                    try Task.checkCancellation()
                    onSelect(.video(movie))
                }
                dismiss()
            } catch {
                if Task.isCancelled { dismiss() } else { message = error.localizedDescription }
            }
        }
    }
}
