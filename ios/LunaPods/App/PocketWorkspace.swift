import AVKit
import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct ImportedMediaFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let fileExtension = received.file.pathExtension.lowercased()
            let allowed = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "mov", "mp4", "m4v", "mpg", "mpeg", "avi"]
            guard allowed.contains(fileExtension) else { throw PhoneLibraryError.unsupportedType }
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("LunaPodsImport-\(UUID().uuidString)")
                .appendingPathExtension(fileExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return ImportedMediaFile(url: copy)
        }
    }
}

private enum StationTag: String, CaseIterable, Identifiable {
    case people, pets, transport, food, architecture, nature, documents, indoors, outdoors
    var id: String { rawValue }
    var label: String {
        switch self {
        case .people: LP.text("人物", "People")
        case .pets: LP.text("动物", "Animals")
        case .transport: LP.text("交通", "Transport")
        case .food: LP.text("食物", "Food")
        case .architecture: LP.text("建筑", "Architecture")
        case .nature: LP.text("自然", "Nature")
        case .documents: LP.text("文档", "Documents")
        case .indoors: LP.text("室内", "Indoors")
        case .outdoors: LP.text("室外", "Outdoors")
        }
    }
}

struct PocketWorkspace: View {
    @ObservedObject var library: PhoneLibrary
    @ObservedObject var station: PocketStation
    @ObservedObject var myLook: MyLookPreview
    var edit: (Data) throws -> Void
    var editRaw: (StationPhoto) -> Void
    var card: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: PhotosPickerItem?
    @State private var selectedKinds: Set<String> = ["photo", "video"]
    @State private var favoritesOnly = false
    @State private var untaggedOnly = false
    @State private var selectedTags = Set<String>()
    @State private var importing = false
    @State private var showingNamePrompt = false
    @State private var albumName = ""
    @State private var editingItem: StationPhoto?
    @State private var playingItem: StationPhoto?
    @State private var optionsOpen = false
    @State private var pairingOpen = false
    @State private var customTag = ""
    @State private var previewingLook: LearnedLook?

    private var visibleItems: [StationPhoto] {
        library.items.filter { item in
            selectedKinds.contains(item.kind.rawValue) &&
            (!favoritesOnly || item.favorite) &&
            (!untaggedOnly || item.tags.isEmpty) &&
            Set(StationPhoto.cleanedTags(item.tags)).isSuperset(of: selectedTags)
        }
    }

    private var availableTags: [String] {
        let used = Set(library.items.flatMap { $0.tags + $0.suggestedTags })
        let common = Set(StationTag.allCases.map(\.rawValue))
        return Array(used.union(common)).sorted()
    }

    private var currentFilter: StationAlbum {
        StationAlbum(name: albumName, kinds: selectedKinds, favoritesOnly: favoritesOnly,
                     untaggedOnly: untaggedOnly, requiredTags: Array(selectedTags))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Button(action: card) {
                        Label("Browse camera SD card", systemImage: "sdcard")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.bordered).padding(.horizontal)
                    lookSuggestions
                    HStack {
                        Text("\(visibleItems.count) \(visibleItems.count == 1 ? "item" : "items")")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        if filtered {
                            Button("Clear filters", action: resetFilters).font(.subheadline)
                        }
                        Button { optionsOpen = true } label: {
                            Label("Filters", systemImage: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        }.accessibilityIdentifier("library.filters")
                    }.padding(.horizontal)
                    if importing { ProgressView("Importing…").padding(.horizontal) }
                    if !library.message.isEmpty { Text(library.message).font(.footnote).padding(.horizontal) }
                    if visibleItems.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: filtered ? "line.3.horizontal.decrease" : "photo.on.rectangle.angled")
                                .font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(filtered ? "No matching media" : "No imports on this iPhone").font(.title3.bold())
                            Text(filtered ? "Clear filters to see the rest of your library." : "Browse the camera SD card above or import from Photos.")
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            if filtered { Button("Show all media", action: resetFilters) }
                            else { importButton.buttonStyle(.borderedProminent) }
                        }.padding(24).padding(.vertical, 40).frame(maxWidth: .infinity)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 3)], spacing: 3) {
                            ForEach(visibleItems) { item in mediaTile(item) }
                        }.padding(.horizontal, 3)
                    }
                }
            }
            .navigationTitle("Library")
            .sheet(item: $previewingLook) { suggestion in
                LibraryLookPreview(library: library, myLook: myLook, suggestion: suggestion)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !library.items.isEmpty || filtered { importButton }
                    Menu {
                        Button { pairingOpen = true } label: { Label("Connect a computer", systemImage: "desktopcomputer") }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Library options")
                }
            }
        }
        .onChange(of: selected) { item in
            guard let item else { return }
            importing = true
            Task { await importMedia(item) }
        }
        .sheet(isPresented: $optionsOpen) {
            NavigationStack {
                List {
                    filterSection
                    savedAlbumsSection
                    Section("On this iPhone") {
                        Toggle("Suggest tags on this iPhone", isOn: Binding(
                            get: { library.automaticTagSuggestions }, set: { library.setAutomaticTagSuggestions($0) }
                        ))
                    }
                }
                .navigationTitle("Library settings")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { optionsOpen = false } } }
                .alert("Save smart album", isPresented: $showingNamePrompt) {
                    TextField("Album name", text: $albumName)
                    Button("Cancel", role: .cancel) {}
                    Button("Save") { saveCurrentAlbum() }
                }
            }
        }
        .sheet(isPresented: $pairingOpen) {
            NavigationStack {
                List { workstationSection }
                    .navigationTitle("Computer connection")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { pairingOpen = false } } }
            }
        }
        .sheet(item: $editingItem) { item in tagEditor(for: library.items.first { $0.id == item.id } ?? item) }
        .sheet(item: $playingItem) { item in
            NavigationStack {
                VideoPlayer(player: AVPlayer(url: library.url(item.id)))
                    .navigationTitle(LP.text("视频预览", "Video preview"))
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(LP.text("完成", "Done")) { playingItem = nil } } }
            }
        }
    }

    private var importButton: some View {
        PhotosPicker(selection: $selected, matching: .any(of: [.images, .videos])) {
            Label("Import media", systemImage: "plus")
        }.disabled(importing).accessibilityIdentifier("library.import")
    }

    private var filtered: Bool {
        selectedKinds != ["photo", "video"] || favoritesOnly || untaggedOnly || !selectedTags.isEmpty
    }

    private func resetFilters() {
        selectedKinds = ["photo", "video"]
        favoritesOnly = false
        untaggedOnly = false
        selectedTags.removeAll()
    }

    private var filterSection: some View {
        Section {
            Toggle(LP.text("照片", "Photos"), isOn: kindBinding("photo"))
            Toggle(LP.text("视频", "Videos"), isOn: kindBinding("video"))
            Toggle(LP.text("只看收藏", "Favourites only"), isOn: $favoritesOnly)
            Toggle(LP.text("只看未标记", "Untagged only"), isOn: $untaggedOnly)
            if !availableTags.isEmpty {
                Text(LP.text("标签筛选（同时符合）", "Tags (all selected must match)"))
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(availableTags, id: \.self) { tag in
                            tagChip(tag, selected: selectedTags.contains(tag)) {
                                if selectedTags.contains(tag) { selectedTags.remove(tag) }
                                else { selectedTags.insert(tag) }
                            }
                        }
                    }
                }
            }
            Button { albumName = ""; showingNamePrompt = true } label: {
                Label(LP.text("保存当前筛选", "Save current filter"), systemImage: "plus.square.on.square")
            }
        } header: { Text(LP.text("组合筛选", "Combine filters")) } footer: {
            Text(LP.text("已显示 \(visibleItems.count) 项", "\(visibleItems.count) items"))
        }
    }

    private var savedAlbumsSection: some View {
        Section(LP.text("智能相册", "Smart albums")) {
            if library.albums.isEmpty {
                Text(LP.text("保存一组筛选条件后，可随时恢复。", "Save a filter to restore it at any time."))
                    .foregroundStyle(.secondary)
            }
            ForEach(library.albums) { album in
                HStack {
                    Button { apply(album); optionsOpen = false } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(album.name).font(.headline)
                            Text(LP.text("\(library.items.filter(album.matches(item:)).count) 项 · 动态筛选", "\(library.items.filter(album.matches(item:)).count) items · live filter"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                    Spacer()
                    Button { library.deleteAlbum(album.id) } label: {
                        Image(systemName: "trash").frame(width: 44, height: 44)
                    }.buttonStyle(.borderless).accessibilityLabel(LP.text("删除智能相册", "Delete smart album"))
                }
            }
        }
    }

    private var workstationSection: some View {
        Section {
            if station.enabled {
                Text("Open this link on your other device.").font(.subheadline)
                ForEach(station.addresses, id: \.self) { address in
                    if let url = URL(string: address) {
                        ShareLink(item: url) {
                            Label(address, systemImage: "square.and.arrow.up").font(.callout)
                        }
                    }
                }
                LabeledContent("Pairing code") {
                    Text(station.code).font(.title2.monospacedDigit()).textSelection(.enabled)
                }
                if !station.fingerprint.isEmpty {
                    DisclosureGroup("Verify the certificate on first connection") {
                        Text(station.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Text("Keep LunaPods open while using the other device.").font(.footnote).foregroundStyle(.secondary)
                Button("End session") { station.stop() }.accessibilityIdentifier("station.enable")
            } else {
                Text("View the camera or download your shots on a computer or another phone. Both devices need a network path to each other.")
                Button("Start pairing") { station.start() }.accessibilityIdentifier("station.enable")
                DisclosureGroup("Use from another network") {
                    Toggle("Include private VPN address", isOn: $station.includeVPN)
                    Text("Connect both devices to your private VPN first. This iPhone also needs a route to Luna and an internet connection.").font(.footnote)
                }
            }
            if !station.error.isEmpty { Text(station.error).font(.footnote) }
        }
    }

    private func mediaTile(_ item: StationPhoto) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Button {
                if item.kind == .video { playingItem = item }
                else if item.rawCapture != nil { editRaw(item); dismiss() }
                else {
                    do { try edit(Data(contentsOf: library.url(item.id))); dismiss() }
                    catch { library.message = error.localizedDescription }
                }
            } label: {
                Rectangle().fill(Color.secondary.opacity(0.12)).aspectRatio(1, contentMode: .fit)
                    .overlay { StudioThumbnail(url: library.displayURL(item), isVideo: item.kind == .video) }
                    .clipped()
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 4) {
                            if item.favorite { Image(systemName: "heart.fill") }
                            if item.kind == .video { Image(systemName: "play.fill") }
                            if item.rawCapture != nil { Text("RAW").font(.caption2.weight(.semibold)) }
                        }.font(.caption).padding(8).foregroundStyle(.white).shadow(radius: 2)
                    }
            }.buttonStyle(.plain)
                .accessibilityLabel("\(item.kind == .video ? "Video" : "Photo"), \(item.date.formatted(date: .long, time: .shortened))")
            Menu {
                Button { library.toggleFavorite(item.id) } label: {
                    Label(item.favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: "heart")
                }
                Button { editingItem = item } label: { Label("Edit tags", systemImage: "tag") }
                if let files = library.rawFiles(item.id) {
                    ShareLink(item: files.raw) { Label("Share DNG", systemImage: "square.and.arrow.up") }
                    if item.rawCapture?.edition != nil {
                        ShareLink(item: library.displayURL(item)) {
                            Label("Share edited photo", systemImage: "square.and.arrow.up")
                        }
                    }
                } else {
                    ShareLink(item: library.url(item.id)) { Label("Share original", systemImage: "square.and.arrow.up") }
                }
            } label: {
                Image(systemName: "ellipsis").font(.caption.bold()).frame(width: 27, height: 24)
                    .background(.black.opacity(0.62), in: Capsule()).foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Media actions")
        }
    }

    private var lookSuggestions: some View {
        let suggestions = myLook.librarySuggestions(library.lookSamples)
        return VStack(alignment: .leading, spacing: 6) {
            if !suggestions.isEmpty {
                Text(LP.text("建议的 My Look", "Suggested My Looks")).font(.headline)
                ForEach(suggestions) { suggestion in
                    Button {
                        previewingLook = suggestion
                    } label: {
                        Label("\(suggestion.context.displayName) · \(suggestion.samples) " +
                              LP.text("张成片", "edits"), systemImage: "sparkles")
                    }.buttonStyle(.borderless)
                }
            }
        }.padding(.horizontal)
    }

    private func tagEditor(for item: StationPhoto) -> some View {
        NavigationStack {
            List {
                if !item.suggestedTags.isEmpty {
                    Section(LP.text("端侧分类建议", "On-device suggestions")) {
                        ForEach(item.suggestedTags, id: \.self) { tag in
                            Label(tagName(tag), systemImage: "sparkles")
                        }
                        Button(LP.text("接受这些建议", "Accept suggestions")) {
                            library.acceptSuggestions(for: item.id)
                            editingItem = nil
                        }
                    }
                }
                Section(LP.text("已标记（同时筛选）", "Tags (all selected must match)")) {
                    ForEach(availableTags, id: \.self) { tag in
                        Toggle(tagName(tag), isOn: Binding(
                            get: { item.tags.contains(tag) },
                            set: { enabled in
                                var tags = item.tags
                                if enabled { tags.append(tag) } else { tags.removeAll { $0 == tag } }
                                library.setTags(tags, for: item.id)
                            }
                        ))
                    }
                    HStack {
                        TextField(LP.text("自定义标签", "Custom tag"), text: $customTag)
                        Button(LP.text("添加", "Add")) {
                            let tag = customTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            guard !tag.isEmpty else { return }
                            library.setTags(item.tags + [tag], for: item.id)
                            customTag = ""
                        }.disabled(customTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if item.classificationState == "failed" {
                    Text(LP.text("端侧分析未成功。仍可手动添加或移除标签。", "On-device analysis did not complete. You can still edit tags manually."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(LP.text("整理素材", "Organise media"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(LP.text("完成", "Done")) { editingItem = nil } } }
        }
    }

    private func kindBinding(_ kind: String) -> Binding<Bool> {
        Binding(get: { selectedKinds.contains(kind) }, set: { enabled in
            if enabled { selectedKinds.insert(kind) } else { selectedKinds.remove(kind) }
        })
    }

    private func tagChip(_ tag: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(tagName(tag)).font(.caption.weight(.medium))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(selected ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.12), in: Capsule())
        }.buttonStyle(.plain)
    }

    private func tagName(_ tag: String) -> String {
        StationTag(rawValue: tag)?.label ?? tag
    }

    private func apply(_ album: StationAlbum) {
        selectedKinds = album.kinds
        favoritesOnly = album.favoritesOnly
        untaggedOnly = album.untaggedOnly
        selectedTags = Set(album.requiredTags)
        albumName = album.name
    }

    private func saveCurrentAlbum() {
        do { try library.saveAlbum(currentFilter) }
        catch { library.message = error.localizedDescription }
    }

    private func importMedia(_ item: PhotosPickerItem) async {
        defer {
            selected = nil
            importing = false
        }
        var stagedURL: URL?
        do {
            guard let received = try await item.loadTransferable(type: ImportedMediaFile.self) else {
                throw PhoneLibraryError.missingFile
            }
            stagedURL = received.url
            let sourceID = item.itemIdentifier.map { "photos:\($0)" } ?? "photos-import:\(UUID().uuidString)"
            _ = try await library.importOriginal(received.url, sourceID: sourceID)
        } catch { library.message = error.localizedDescription }
        if let stagedURL { try? FileManager.default.removeItem(at: stagedURL) }
    }
}

private extension LookContext {
    var displayName: String {
        let subject = family?.rawValue.capitalized ?? scope.scene.rawValue
        let tones: String
        switch light {
        case .lowKey: tones = LP.text("暗调", "Low key")
        case .balanced: tones = LP.text("均衡", "Balanced")
        case .highKey: tones = LP.text("亮调", "High key")
        }
        return "\(subject) · \(scope.scale.rawValue) · \(tones)"
    }
}

private struct LibraryLookPreview: View {
    @ObservedObject var library: PhoneLibrary
    @ObservedObject var myLook: MyLookPreview
    let suggestion: LearnedLook
    @Environment(\.dismiss) private var dismiss
    @State private var images: (original: UIImage, edited: UIImage)?
    @State private var original = false
    @State private var naming = false
    @State private var name = ""
    @State private var error = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let images {
                    Image(uiImage: original ? images.original : images.edited)
                        .resizable().scaledToFit().frame(maxHeight: 480)
                    Picker(LP.text("对照", "Comparison"), selection: $original) {
                        Text(LP.text("原图", "Original")).tag(true)
                        Text(LP.text("滤镜", "My Look")).tag(false)
                    }.pickerStyle(.segmented)
                    Button(LP.text("保存并命名滤镜", "Name and save look")) { naming = true }
                        .buttonStyle(.borderedProminent)
                } else if error.isEmpty {
                    ProgressView(LP.text("正在渲染预览…", "Rendering preview…"))
                }
                if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }.padding()
                .navigationTitle(suggestion.context.displayName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button(LP.text("关闭", "Close")) { dismiss() }
                } }
                .alert(LP.text("命名 My Look", "Name this My Look"), isPresented: $naming) {
                    TextField(LP.text("滤镜名称", "Look name"), text: $name)
                    Button(LP.text("保存", "Save")) {
                        if myLook.nameLook(suggestion, name: name) {
                            library.message = LP.text("已保存。下次在 My Look 的已保存滤镜中可以使用。",
                                                      "Saved. Find this look in My Look › Saved looks.")
                            dismiss()
                        } else {
                            error = LP.text("请用 1–48 个字符，并选择一个未使用的名称。",
                                            "Choose an unused name of 1–48 characters.")
                        }
                    }
                    Button(LP.text("取消", "Cancel"), role: .cancel) {}
                }
                .task { await render() }
        }
    }

    @MainActor private func render() async {
        guard let item = library.sampleItem(suggestion.id), let files = library.rawFiles(item.id) else {
            error = LP.text("未找到这组滤镜的原片。", "The source photo for this look is missing.")
            return
        }
        let context = suggestion.context
        let grade = suggestion.grade
        do {
            let frames = try await Task.detached(priority: .userInitiated) {
                let (asset, _) = try RawPhotoEdit.open(file: files.raw, companion: files.jpeg, preview: nil,
                    subject: nil, scope: context.scope, ownsFile: false, savedContext: context, prepareMask: false)
                return (asset.originalPreview, try asset.render(grade, mask: nil))
            }.value
            guard !Task.isCancelled else { return }
            images = (UIImage(cgImage: frames.0), UIImage(cgImage: frames.1))
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct StudioThumbnail: View {
    let url: URL
    let isVideo: Bool
    @State private var thumbnail: UIImage?

    var body: some View {
        Group {
            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() }
            else { Image(systemName: isVideo ? "video" : "photo") }
        }
        .task(id: url) {
            let result = await Task.detached(priority: .utility) { () -> UIImage? in
                if isVideo {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 384, height: 384)
                    guard let frame = try? generator.copyCGImage(at: .zero, actualTime: nil) else { return nil }
                    return UIImage(cgImage: frame)
                }
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 384]
                guard let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                return UIImage(cgImage: frame)
            }.value
            if !Task.isCancelled { thumbnail = result }
        }
    }
}
