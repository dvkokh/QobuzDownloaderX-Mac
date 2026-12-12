import QobuzCore
import SwiftUI

private typealias PickerState<Value> = SwiftUI.State<Value>

struct ReleasePickerView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let link: QobuzLink

    enum Filter: String, CaseIterable, Identifiable {
        case all = "Все релизы", albums = "Альбомы", singles = "Синглы и EP"
        var id: String { rawValue }
        func includes(_ album: Album) -> Bool {
            switch self {
            case .all: true
            case .albums: album.release_type?.lowercased() != "single" && album.release_type?.lowercased() != "ep"
            case .singles: album.release_type?.lowercased() == "single" || album.release_type?.lowercased() == "ep"
            }
        }
    }

    @PickerState private var name = ""
    @PickerState private var albums: [Album] = []
    @PickerState private var total = 0
    @PickerState private var selection = Set<QobuzID>()
    @PickerState private var filter: Filter = .all
    @PickerState private var isLoading = true
    @PickerState private var isLoadingMore = false
    @PickerState private var loadError: String?

    private var visible: [Album] { albums.filter { filter.includes($0) } }
    private var selectedVisibleCount: Int { visible.filter { selection.contains($0.id) }.count }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    if name.isEmpty {
                        if link.kind == .artist {
                            Text("Релизы исполнителя").font(.title2.bold()).lineLimit(1)
                        } else {
                            Text("Релизы лейбла").font(.title2.bold()).lineLimit(1)
                        }
                    } else {
                        Text(name).font(.title2.bold()).lineLimit(1)
                    }
                }
                HStack {
                    Picker("Тип", selection: $filter) {
                        ForEach(Filter.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
                    Spacer()
                    Button("Все") { selectVisible(true) }
                    Button("Никакие") { selectVisible(false) }
                }
                Text(L10n.format("Selected: %ld", selection.count)
                     + (total > albums.count ? " · " + L10n.format("loaded %ld of %ld", albums.count, total) : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(20)
            Divider()
            Group {
                if isLoading {
                    ProgressView("Загрузка каталога…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    ContentUnavailableView("Не удалось загрузить релизы", systemImage: "exclamationmark.triangle",
                                           description: Text(loadError))
                } else if visible.isEmpty {
                    ContentUnavailableView("Нет релизов выбранного типа", systemImage: "opticaldisc")
                } else {
                    List(visible, selection: $selection) { album in
                        HStack(spacing: 12) {
                            Image(systemName: selection.contains(album.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection.contains(album.id) ? Color.accentColor : Color.secondary)
                            CoverView(url: album.image?.url)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(album.displayTitle).lineLimit(1)
                                Text([album.release_date_original?.prefix(4).description, album.release_type, album.tracks_count.map { L10n.trackCount($0) }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !store.jobs.isEmpty {
                                let count = store.jobs.filter { $0.item.album?.id == album.id }.count
                                if count > 0 { Text(L10n.format("In queue: %ld", count)).font(.caption).foregroundStyle(.secondary) }
                            }
                        }.tag(album.id).padding(.vertical, 3)
                    }.listStyle(.inset)
                }
            }
            Divider()
            HStack {
                if total > albums.count {
                    Button {
                        Task { await loadMore() }
                    } label: {
                        if isLoadingMore { ProgressView().controlSize(.small) } else { Text(L10n.format("Load more (%ld)", total - albums.count)) }
                    }.disabled(isLoadingMore)
                }
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.format("Add selected (%ld)", selection.count)) {
                    store.addAlbums(selection.map(\.value))
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(selection.isEmpty)
            }.padding(16)
        }.frame(minWidth: 680, idealWidth: 740, minHeight: 520, idealHeight: 640)
        .task { await loadInitial() }
    }

    private func selectVisible(_ select: Bool) {
        for album in visible {
            if select { selection.insert(album.id) } else { selection.remove(album.id) }
        }
    }

    private func loadInitial() async {
        guard let credentials = store.credentials else { return }
        isLoading = true
        do {
            let page = try await QobuzAPI(credentials: credentials).releases(for: link)
            name = page.name
            albums = page.albums.items
            total = page.albums.total ?? albums.count
            selection = Set(albums.map(\.id))
        } catch { loadError = error.localizedDescription }
        isLoading = false
    }

    private func loadMore() async {
        guard let credentials = store.credentials, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await QobuzAPI(credentials: credentials).releases(for: link, offset: albums.count)
            let existing = Set(albums.map(\.id))
            let fresh = page.albums.items.filter { !existing.contains($0.id) }
            albums += fresh
            total = page.albums.total ?? albums.count
            for album in fresh { selection.insert(album.id) }
        } catch { store.error = error.localizedDescription }
    }
}
