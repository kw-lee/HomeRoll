import Messages
import SwiftUI

@MainActor
final class MessagesViewController: MSMessagesAppViewController {
    private var picker: UIHostingController<PhotoPicker>?

    override func willBecomeActive(with conversation: MSConversation) {
        super.willBecomeActive(with: conversation)
        clearPicker()
        let picker = UIHostingController(rootView: PhotoPicker(expand: { [weak self] in
            self?.requestPresentationStyle(.expanded)
        }, insert: { [weak self, weak conversation] url, name in
            guard let conversation, self?.activeConversation === conversation else { throw CancellationError() }
            try await conversation.insertAttachment(url, withAlternateFilename: name)
            self?.requestPresentationStyle(.compact)
        }))
        self.picker = picker
        addChild(picker)
        picker.view.frame = view.bounds
        picker.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(picker.view)
        picker.didMove(toParent: self)
    }

    override func didResignActive(with conversation: MSConversation) {
        super.didResignActive(with: conversation)
        clearPicker()
    }

    private func clearPicker() {
        picker?.willMove(toParent: nil)
        picker?.view.removeFromSuperview()
        picker?.removeFromParent()
        picker = nil
    }
}

private struct PhotoPicker: View {
    let expand: () -> Void
    let insert: @MainActor (URL, String) async throws -> Void
    @State private var library = try? AttachmentLibrary()
    @State private var collection = AttachmentLibrary.Collection.recent
    @State private var albums: [AttachmentAlbum] = []
    @State private var photos: [AttachmentPhoto] = []
    @State private var search = ""
    @State private var cursor: String?
    @State private var loading = false
    @State private var failed = false
    @State private var selected: AttachmentPhoto?
    @State private var showSearch = false
    @State private var revision = UUID()

    private var title: String {
        switch collection {
        case .recent: String(localized: "Recent", table: "Attachments")
        case .favorites: String(localized: "Favorites", table: "Attachments")
        case .album(let id): albums.first { $0.id == id }?.albumName ?? "HomeRoll"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Menu {
                    Button(String(localized: "Recent", table: "Attachments")) { collection = .recent }
                    Button(String(localized: "Favorites", table: "Attachments")) { collection = .favorites }
                    Menu(String(localized: "Albums", table: "Attachments")) {
                        ForEach(albums) { album in
                            Button(album.albumName) { collection = .album(album.id) }
                        }
                    }.disabled(albums.isEmpty)
                } label: {
                    HStack { Text(title).lineLimit(1).bold(); Image(systemName: "chevron.down") }
                }
                Spacer()
                Button {
                    showSearch.toggle()
                    if showSearch { expand() } else { search = "" }
                } label: {
                    Image(systemName: showSearch ? "xmark.circle.fill" : "magnifyingglass")
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(String(localized: "Search filenames", table: "Attachments"))
            }.padding(.horizontal)
            if showSearch {
                TextField(String(localized: "Search filenames", table: "Attachments"), text: $search)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled().padding(.horizontal)
            }
            if let library {
                if failed { HStack { Text(String(localized: "Couldn’t load photos.", table: "Attachments")); retry }.font(.footnote) }
                ScrollView {
                    LazyVGrid(columns: [.init(.adaptive(minimum: 86), spacing: 2)], spacing: 2) {
                        ForEach(photos) { photo in
                            Button { selected = photo } label: {
                                Thumbnail(library: library, photo: photo)
                            }.buttonStyle(.plain).accessibilityLabel(photo.originalFileName ?? photo.filename)
                        }
                    }
                    if loading { ProgressView() }
                    else if cursor != nil && !failed {
                        Button(String(localized: "Load more", table: "Attachments")) { revision = UUID() }
                            .padding()
                    } else if photos.isEmpty && !failed {
                        Text(String(localized: "No photos", table: "Attachments")).foregroundStyle(.secondary)
                    }
                }.id(collection)
            } else {
                Spacer()
                Text(String(localized: "Sign in to HomeRoll first.", table: "Attachments"))
                retry
                Spacer()
            }
        }
        .disabled(selected != nil)
        .overlay { if selected != nil { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
        .onChange(of: collection) { reset() }
        .onChange(of: search) { reset() }
        .task(id: revision) { await load() }
        .task(id: selected?.id) {
            guard let selected, let library else { return }
            defer { self.selected = nil }
            do {
                let photo = try await library.photo(selected.id)
                let data = try await library.jpeg(photo.id, thumbnail: false)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
                try data.write(to: url, options: .completeFileProtection)
                defer { try? FileManager.default.removeItem(at: url) }
                try library.validate()
                try await insert(url, photo.filename)
            } catch { handle(error) }
        }
    }

    private var retry: some View {
        Button(String(localized: "Retry", table: "Attachments")) {
            library = try? AttachmentLibrary()
            albums = []
            reset()
        }
    }

    private func reset() {
        photos = []
        cursor = nil
        failed = false
        revision = UUID()
    }

    private func handle(_ error: Error) {
        guard !Task.isCancelled else { return }
        if case AttachmentError.signedOut = error { library = nil; photos = []; albums = []; collection = .recent }
        failed = true
    }

    private func load() async {
        guard let library else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            if !search.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
            let page = try await library.photos(collection, filename: search, cursor: cursor)
            try library.validate()
            var seen = Set(photos.map(\.id))
            photos += page.items.filter { seen.insert($0.id).inserted }
            cursor = page.nextCursor
            loading = false
            if albums.isEmpty {
                let list = try await library.albums()
                try library.validate()
                albums = list
            }
        } catch { handle(error) }
    }
}

private struct Thumbnail: View {
    let library: AttachmentLibrary
    let photo: AttachmentPhoto
    @State private var image: UIImage?
    var body: some View {
        Color.secondary.opacity(0.12).aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else { Image(systemName: "photo").foregroundStyle(.secondary) }
            }.clipped()
            .task(id: photo.id) {
                if let data = try? await library.jpeg(photo.id, thumbnail: true), !Task.isCancelled {
                    image = UIImage(data: data)
                }
            }.onDisappear { image = nil }
    }
}
