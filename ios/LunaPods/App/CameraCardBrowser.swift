import SwiftUI
import UniformTypeIdentifiers

struct CameraCardBrowser: View {
    @ObservedObject var model: TrackingViewModel
    @ObservedObject var library: PhoneLibrary
    @StateObject private var media = CameraCardMedia()
    @Environment(\.dismiss) private var dismiss
    @State private var exporting = false
    @State private var exportURLs: [URL] = []
    @State private var showExportNotice = false

    private var connected: Bool { model.controlTarget == .lunaDirect && model.lunaState == .connected }

    var body: some View {
        NavigationStack {
            List { introSection; mediaSection; downloadSection; backupSection }
            .navigationTitle(LP.text("相机原片", "Camera originals"))
            .toolbar { toolbar }
            .sheet(isPresented: $exporting) {
                CameraCardExportPicker(urls: exportURLs) {
                    exporting = false
                    showExportNotice = true
                } onCancel: { exporting = false }
                .ignoresSafeArea()
            }
            .alert(LP.text("已交给文件提供商", "Handed to Files provider"), isPresented: $showExportNotice) {
                Button(LP.text("好", "OK"), role: .cancel) { }
            } message: {
                Text(LP.text("本次原片副本已交给所选提供商。是否以及何时上传到云端，由该提供商决定。", "Copies of this import batch were handed to the selected provider. The provider controls whether and when they upload to the cloud."))
            }
            .task(id: connected) { if connected { await media.refresh(model: model) } }
            .onDisappear {
                media.cancelDownloads()
                media.cancelObsoleteThumbnails()
            }
        }
    }

    private var introSection: some View {
        Section {
            HStack {
                Text(LP.text("连接相机 Wi-Fi 后浏览 SD 卡原片。缩略图按需加载；导入前会校验 HTTP 状态与完整文件大小。", "Connect to the camera Wi-Fi to browse SD card originals. Thumbnails load on demand; imports verify HTTP status and the complete file size."))
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button { Task { await media.refresh(model: model) } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                }.disabled(!connected || media.downloading || media.refreshing)
                    .accessibilityLabel(LP.text("刷新 SD 卡", "Refresh SD card"))
            }
            if !connected {
                Label(LP.text("请先连接 Luna Ultra。", "Connect to Luna Ultra first."), systemImage: "wifi.slash")
                    .foregroundStyle(.secondary)
            }
            if !media.files.isEmpty && !media.message.isEmpty { Text(media.message).font(.footnote).textSelection(.enabled) }
        } header: { Text(LP.text("Luna SD 卡", "Luna SD Card")) }
    }

    @ViewBuilder private var mediaSection: some View {
        if media.files.isEmpty { emptyState }
        else {
            Section {
                ForEach(media.files) { item in mediaRow(item) }
            } header: {
                HStack {
                    Text(LP.text("照片与视频原片", "Photo and video originals"))
                    Spacer()
                    let count = media.selectedFiles(library: library).count
                    Text(LP.text("待导入 \(count)", "\(count) to import"))
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            if media.refreshing {
                ProgressView("Reading camera SD card…")
            } else if connected {
                Image(systemName: "sdcard").font(.largeTitle).foregroundStyle(.secondary)
                Text(media.message.isEmpty ? "Waiting for the camera directory…" : media.message)
                    .font(.subheadline).multilineTextAlignment(.center)
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 28).listRowSeparator(.hidden)
    }

    private func mediaRow(_ item: CameraCardItem) -> some View {
        HStack(spacing: 12) {
            Button { media.toggle(item) } label: {
                let selected = media.isSelected(item)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 40, height: 48)
            }.buttonStyle(.plain).accessibilityLabel(media.isSelected(item)
                ? LP.text("取消选择", "Deselect") : LP.text("选择", "Select"))
            thumbnail(for: item)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.filename).font(.subheadline).lineLimit(1).textSelection(.enabled)
                mediaMetadata(item)
            }
            Spacer(minLength: 0)
        }.contentShape(Rectangle())
            .onAppear { media.setVisible(item, visible: true, model: model) }
            .onDisappear { media.setVisible(item, visible: false, model: model) }
    }

    private func mediaMetadata(_ item: CameraCardItem) -> some View {
        HStack(spacing: 8) {
            Label(item.isVideo ? LP.text("视频", "Video") : LP.text("照片", "Photo"),
                  systemImage: item.isVideo ? "video" : "photo")
            Text(formattedSize(item.size))
            if let stamp = item.stamp, let fileDate = date(stamp) { Text(fileDate, style: .date) }
            if media.isImported(item, library: library) { Text(LP.text("已导入", "Imported")).foregroundStyle(.tint) }
        }.font(.caption2).foregroundStyle(.secondary)
    }

    @ViewBuilder private var downloadSection: some View {
        if media.downloading {
            Section {
                ProgressView(value: media.progress)
                Button(role: .destructive) { media.cancelDownloads() } label: {
                    Label(LP.text("取消导入", "Cancel import"), systemImage: "xmark.circle")
                }
            } header: { Text(LP.text("正在下载原片", "Downloading originals")) }
        }
    }

    private var backupSection: some View {
        Section {
            Text(LP.text("仅备份刚才这批导入的原片。云备份会打开 iOS 文件提供商。选择 iCloud Drive、网盘或 NAS 后，本机会把副本交给该提供商；云端上传进度由提供商管理。", "Backs up only the originals imported in the latest batch. Cloud backup opens the iOS Files provider. Choose iCloud Drive, a cloud drive, or NAS to hand it a copy; the provider manages any upload progress."))
                .font(.footnote).foregroundStyle(.secondary)
            Button { prepareExport() } label: {
                Label(LP.text("备份本次导入…", "Back up this import batch…"), systemImage: "icloud.and.arrow.up")
            }.disabled(media.downloading || media.lastImportedSourceIDs.isEmpty)
        } header: { Text(LP.text("备份到文件或网盘", "Back up to Files or cloud storage")) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button(LP.text("关闭", "Close")) { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
            Button { media.importSelected(model: model, library: library) } label: {
                Label(LP.text("导入", "Import"), systemImage: "square.and.arrow.down")
            }.disabled(!connected || media.selectedFiles(library: library).isEmpty || media.downloading)
        }
    }

    @ViewBuilder private func thumbnail(for item: CameraCardItem) -> some View {
        if let image = media.thumbnails[item.id] {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: 70, height: 52).clipped().clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.secondary.opacity(0.12))
                if media.thumbnailLoading.contains(item.id) { ProgressView().controlSize(.small) }
                else { Image(systemName: item.isVideo ? "video" : "photo").foregroundStyle(.secondary) }
            }.frame(width: 70, height: 52)
        }
    }

    private func formattedSize(_ bytes: UInt64?) -> String {
        guard let bytes else { return LP.text("大小未知", "Size unknown") }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    private func date(_ stamp: UInt64) -> Date? {
        guard stamp >= 10_000_000_000_000 else { return nil }
        let digits = String(stamp)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.date(from: String(digits.prefix(14)))
    }

    private func prepareExport() {
        exportURLs = library.items.filter { item in item.sourceID.map(media.lastImportedSourceIDs.contains) == true }
            .map { library.url($0.id) }
        guard !exportURLs.isEmpty else { return }
        exporting = true
    }
}

private struct CameraCardExportPicker: UIViewControllerRepresentable {
    let urls: [URL]
    let onExport: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onExport: onExport, onCancel: onCancel) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) { }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onExport: () -> Void
        let onCancel: () -> Void
        init(onExport: @escaping () -> Void, onCancel: @escaping () -> Void) {
            self.onExport = onExport; self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onExport() }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onCancel() }
    }
}
