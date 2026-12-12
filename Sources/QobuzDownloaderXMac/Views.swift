import AppKit
import QobuzCore
import SwiftUI
import UniformTypeIdentifiers

// Disambiguate the property wrapper from newer SDKs' @State macro.
private typealias ViewState<Value> = SwiftUI.State<Value>

struct ContentView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        Group {
            if store.credentials == nil { LoginView() }
            else {
                NavigationSplitView(columnVisibility: $store.columnVisibility) {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 220, ideal: 220, max: 220)
                } detail: {
                    Group {
                        switch store.section {
                        case .queue: QueueView()
                        case .search: SearchView()
                        case .favorites: FavoritesView()
                        case .settings: PreferencesView()
                        case .log: LogView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle("")
                    .modifier(SearchToolbar(store: store))
                }
                .animation(.easeInOut(duration: 0.25), value: store.columnVisibility)
                .sheet(item: $store.releaseLink) { link in
                    ReleasePickerView(link: link).environmentObject(store)
                }
            }
        }
        .background(WindowChrome(enabled: store.credentials != nil))
        .modifier(WindowToolbarChrome())
        .onOpenURL { store.handleIncomingURL($0) }
        .onReceive(store.$jobs) { jobs in
            let remaining = jobs.filter { $0.status == .waiting || $0.status == .downloading }.count
            let progress: Double? = jobs.contains { $0.status == .downloading }
                ? (jobs.isEmpty ? 0 : jobs.map(\.progress).reduce(0, +) / Double(jobs.count)) : nil
            SystemIntegration.updateDock(remaining: remaining, progress: progress)
        }
    }
}

private struct SidebarView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        List(selection: $store.section) {
            ForEach(AppSection.allCases) { section in
                Label(LocalizedStringKey(section.rawValue), systemImage: section.symbol).tag(section)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 12) {
                AppIconView(size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("QBDLX").font(.title2.bold())
                    Text("Mac").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 10) {
                Label(store.credentials?.displayName ?? "Qobuz", systemImage: "person.crop.circle")
                    .font(.callout).lineLimit(1)
                Spacer()
                Button { store.signOut() } label: {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(.borderless)
                .help("Сменить аккаунт")
                .accessibilityLabel("Сменить аккаунт")
                .disabled(store.isRunning || store.isResolving)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct WindowChrome: NSViewRepresentable {
    let enabled: Bool

    func makeCoordinator() -> Coordinator { Coordinator(enabled: enabled) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        configure(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.enabled = enabled
        configure(nsView, coordinator: context.coordinator)
    }

    private func configure(_ view: NSView, coordinator: Coordinator) {
        DispatchQueue.main.async { coordinator.configure(view) }
    }

    @MainActor
    final class Coordinator: NSObject {
        var enabled: Bool

        init(enabled: Bool) { self.enabled = enabled }

        func configure(_ view: NSView) {
            guard let window = view.window else { return }
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            if enabled {
                // A transparent title bar disables the system scroll-edge effect.
                window.title = "QobuzDownloaderX"
                window.titlebarAppearsTransparent = false
                window.titlebarSeparatorStyle = .automatic
            } else {
                window.title = ""
                window.titlebarAppearsTransparent = true
                window.titlebarSeparatorStyle = .none
            }
        }
    }
}

private struct ScrollEdgeChrome: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

private struct WindowToolbarChrome: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbarBackgroundVisibility(.automatic, for: .windowToolbar)
        } else {
            content
        }
    }
}

private struct AppIconView: View {
    let size: CGFloat

    var body: some View {
        if let icon = NSImage(named: NSImage.applicationIconName) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: size))
                .frame(width: size, height: size)
        }
    }
}

struct LoginView: View {
    @EnvironmentObject private var store: AppStore
    @ViewState<Bool> private var useToken = false
    @ViewState<Bool> private var browserPresented = false
    @ViewState<String> private var token = ""
    @ViewState<String> private var appID = ""
    @ViewState<String> private var secret = ""
    @ViewState<Bool> private var advanced = false
    @ViewState<Bool> private var remember = true
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 24) {
                Text("Ваша музыка.\nНа вашем Mac.").font(.system(size: 38, weight: .semibold)).tracking(-1)
                HStack(spacing: 14) {
                    AppIconView(size: 58)
                    Text("QobuzDownloaderX\nНативная версия для Apple Silicon")
                        .font(.title3).foregroundStyle(.white.opacity(0.65)).lineSpacing(6)
                }
                Spacer()
                Label("SwiftUI · arm64 · macOS 14+", systemImage: "apple.logo")
                    .font(.caption).foregroundStyle(.white.opacity(0.5))
            }.padding(.horizontal, 48).padding(.top, 16).padding(.bottom, 48)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .foregroundStyle(.white)
                .background(Color(red: 0.045, green: 0.12, blue: 0.14).ignoresSafeArea(edges: .top))
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Подключить Qobuz").font(.largeTitle.bold())
                        Text("Войдите в аккаунт с действующей подпиской.").foregroundStyle(.secondary)
                    }
                    if !store.savedAccounts.isEmpty {
                        Menu("Сохранённые аккаунты") {
                            ForEach(store.savedAccounts, id: \.userID) { account in
                                Button(account.displayName) { Task { await store.useAccount(account) } }
                            }
                        }.disabled(store.isLoggingIn)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Способ входа")
                        Picker("", selection: $useToken) {
                            Text("Войти на сайте Qobuz").tag(false)
                            Text("Токен").tag(true)
                        }.pickerStyle(.segmented).labelsHidden()
                        .frame(maxWidth: .infinity)
                    }
                    if useToken {
                        SecureField("User Auth Token", text: $token).textFieldStyle(.roundedBorder)
                    } else {
                        Label("Откроется защищённая страница Qobuz. Введите данные на ней; сессию приложение получит автоматически.", systemImage: "globe")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if useToken { DisclosureGroup("App ID и App Secret", isExpanded: $advanced) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Оставьте пустыми для автоматического определения параметров веб-плеера.")
                                .font(.caption).foregroundStyle(.secondary)
                            TextField("App ID", text: $appID).textFieldStyle(.roundedBorder)
                            SecureField("App Secret", text: $secret).textFieldStyle(.roundedBorder)
                        }.padding(.top, 6)
                    }
                    }
                    Toggle("Сохранить сессию в Связке ключей", isOn: $remember).font(.callout)
                    Button(action: signIn) {
                        HStack {
                            if store.isLoggingIn { ProgressView().controlSize(.small) }
                            Text(store.isLoggingIn ? "Подключение…" : "Войти").frame(maxWidth: .infinity)
                        }.padding(.vertical, 6)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(store.isLoggingIn || (useToken && token.isEmpty))
                    Text("Пароль не сохраняется. Токен сессии и параметры приложения хранятся в Keychain, если включено сохранение.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text("Новый API Qobuz поддерживается. Качество и доступность музыки определяются вашим аккаунтом.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 44).padding(.top, 10).padding(.bottom, 44).frame(maxWidth: 510)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor).ignoresSafeArea())
        }
        .sheet(isPresented: $browserPresented) {
            BrowserLoginView { session in
                browserPresented = false
                Task { await store.login(email: "", password: "", token: session.token, appID: "", secret: "", remember: remember, expectedUserID: session.userID) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Spacer(minLength: 0)
            }
        }
    }
    private func signIn() {
        guard !store.isLoggingIn else { return }
        if !useToken { browserPresented = true; return }
        guard !token.isEmpty else { return }
        Task {
            await store.login(email: "", password: "", token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                              appID: appID, secret: secret, remember: remember)
            if store.credentials != nil { token = ""; secret = "" }
        }
    }

}

struct QueueView: View {
    @EnvironmentObject private var store: AppStore
    @ViewState<String> private var links = ""
    @ViewState<Set<QueueRowID>> private var selection = []
    @ViewState<Set<String>> private var expandedAlbums = []
    @ViewState<Bool> private var confirmClear = false
    @ViewState<Bool> private var dropTargeted = false
    @FocusState private var linkFocused: Bool

    private var entries: [QueueEntry] { QueueEntry.build(from: store.jobs) }

    var body: some View {
        List(selection: $selection) {
            VStack(alignment: .leading, spacing: 10) {
                if store.canRetry || store.totalSpeed > 0 {
                    HStack(alignment: .firstTextBaseline) {
                        if store.canRetry {
                            Button("Повторить ошибки") { store.retry() }.disabled(store.isRunning)
                        }
                        Spacer()
                        if store.totalSpeed > 0 {
                            Label(ByteCountFormatter.string(fromByteCount: Int64(store.totalSpeed), countStyle: .binary) + "/с",
                                  systemImage: "speedometer")
                                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                HStack(spacing: 12) {
                    TextField("Ссылка Qobuz — можно вставить несколько через пробел", text: $links)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(linkFocused ? Color.accentColor : Color(nsColor: .separatorColor),
                                        lineWidth: linkFocused ? 2 : 1)
                        }
                        .focused($linkFocused)
                        .onSubmit(add)
                    Button { store.pasteLinks() } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 16))
                            .frame(width: 40, height: 40)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .help("Вставить ссылки из буфера (⇧⌘V)")
                    .disabled(store.isResolving)
                    Button(action: add) {
                        Group {
                            if store.isResolving {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Label("Добавить", systemImage: "plus")
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isResolving || links.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
            .padding(.bottom, 14)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()

            if store.jobs.isEmpty {
                ContentUnavailableView {
                    Label("Добавьте музыку в очередь", systemImage: "arrow.down.circle.dotted")
                } description: {
                    Text("Перетащите ссылку в окно или вставьте ссылку на трек, альбом, плейлист, исполнителя или лейбл.\nОчередь сохраняется между запусками.")
                }
                .frame(maxWidth: .infinity, minHeight: 340)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .selectionDisabled()
            } else {
                ForEach(entries) { entry in
                    switch entry {
                    case .single(let job):
                        JobRow(job: job, details: store.options.showDetails) { store.remove(job) }
                            .tag(QueueRowID.job(job.id))
                            .contextMenu { jobMenu(job) }
                    case .album(let group):
                        AlbumGroupRow(group: group, collapsed: !expandedAlbums.contains(group.id)) {
                            toggle(group.id)
                        } onRemove: {
                            store.removeSelection([.album(group.id)])
                        }
                        .tag(QueueRowID.album(group.id))
                        .contextMenu {
                            Button(expandedAlbums.contains(group.id) ? "Свернуть" : "Развернуть") { toggle(group.id) }
                            Divider()
                            Button("Удалить альбом из очереди", role: .destructive) { store.removeSelection([.album(group.id)]) }
                        }
                        if expandedAlbums.contains(group.id) {
                            ForEach(group.jobs) { job in
                                JobRow(job: job, details: store.options.showDetails, indented: true) { store.remove(job) }
                                    .tag(QueueRowID.job(job.id))
                                    .contextMenu { jobMenu(job) }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .id(store.queueRevision)
        .onDeleteCommand { deleteSelection() }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu {
                    Picker("Качество", selection: $store.quality) {
                        ForEach(AudioQuality.allCases) { quality in
                            Text(LocalizedStringKey(quality.title)).tag(quality)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "waveform")
                }
                .disabled(store.isRunning)
                .help(L10n.string("Качество") + ": " + store.quality.title)
                .accessibilityLabel("Качество")
            }
            ToolbarItem(placement: .principal) {
                Button {
                    if store.isRunning { store.stop() } else { store.start() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: store.isRunning ? "stop.fill" : "arrow.down.circle")
                        Text(store.isRunning ? "Остановить" : "Скачать")
                    }
                }
                .disabled(!store.isRunning && store.waitingCount == 0)
                .help(store.isRunning ? "Остановить" : "Скачать")
                .accessibilityLabel(store.isRunning ? "Остановить" : "Скачать")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    store.clearFinished()
                    selection.removeAll()
                } label: {
                    Image(systemName: "checkmark.circle")
                }
                .disabled(store.doneCount == 0)
                .help("Убрать готовые")
                .accessibilityLabel("Убрать готовые")

                Button {
                    confirmClear = true
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(store.jobs.isEmpty)
                .help("Очистить очередь")
                .accessibilityLabel("Очистить очередь")
            }
        }
        .onDrop(of: [.url, .text, .plainText], isTargeted: $dropTargeted) { providers in
            store.handleDrop(providers)
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.08)))
                    .overlay { Label("Отпустите ссылки Qobuz", systemImage: "arrow.down.doc")
                        .font(.title3.bold()).padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
                    .padding(8).allowsHitTesting(false)
            }
        }
        .confirmationDialog("Очистить очередь?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button(L10n.format("Clear queue (%ld)", store.jobs.count), role: .destructive) {
                selection.removeAll()
                store.clearQueue()
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Все треки и альбомы будут удалены из очереди. Уже скачанные файлы останутся на диске.")
        }
        .modifier(ScrollEdgeChrome())
    }

    @ViewBuilder
    private func jobMenu(_ job: DownloadJob) -> some View {
        if let file = job.file {
            Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        if selection.contains(.job(job.id)), selection.count > 1 {
            Button(L10n.format("Delete selected (%ld)", store.removableCount(in: selection)), role: .destructive) { deleteSelection() }
        } else {
            Button("Удалить из очереди", role: .destructive) { store.remove(job) }
                .disabled(job.status == .downloading)
        }
    }

    private func toggle(_ albumID: String) {
        if expandedAlbums.contains(albumID) { expandedAlbums.remove(albumID) } else { expandedAlbums.insert(albumID) }
    }

    private func deleteSelection() {
        store.removeSelection(selection)
        selection.removeAll()
    }

    private func add() {
        guard !links.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !store.isResolving else { return }
        store.addLinks(links)
        links = ""
    }
}

struct JobRow: View {
    let job: DownloadJob
    var details = true
    var indented = false
    var onRemove: (() -> Void)? = nil
    @ViewState private var hovering = false
    var body: some View {
        HStack(spacing: 14) {
            CoverView(url: job.item.album?.image?.url)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.item.track.displayTitle).font(.body.weight(.medium)).lineLimit(1)
                Text("\(job.item.track.artistName) · \(job.item.album?.displayTitle ?? "")")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if details {
                    Text(L10n.format("Qobuz ID: %@ · %ld s · %@", job.item.track.id.value, job.item.track.duration ?? 0, job.item.album?.release_date_original ?? ""))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                if let message = job.message {
                    Text(message).font(.caption).foregroundStyle(job.status == .failed ? .red : .secondary)
                        .lineLimit(3).textSelection(.enabled)
                }
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 5) {
                HStack(spacing: 6) {
                    if job.status == .downloading, let speed = job.speed, speed > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .binary) + "/с")
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(LocalizedStringKey(job.status.rawValue)).font(.caption).foregroundStyle(statusColor)
                }
                if job.status == .downloading {
                    ProgressView(value: job.progress).frame(width: 110)
                    Text(job.progress, format: .percent.precision(.fractionLength(0))).font(.caption2).monospacedDigit()
                }
            }.frame(minWidth: 105)
            if let onRemove {
                Button(role: .destructive, action: onRemove) {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .padding(.trailing, 8)
                .opacity(hovering && job.status != .downloading ? 1 : 0)
                .disabled(job.status == .downloading)
                .help("Удалить из очереди")
            }
        }
        .padding(.leading, indented ? AlbumGroupRow.coverInset + CoverView.size / 2 : 0)
        .padding(.vertical, 8)
        .onHover { hovering = $0 }
    }
    var statusColor: Color {
        switch job.status {
        case .failed, .unavailable: .red
        case .completed, .skipped: .green
        default: .secondary
        }
    }
}

struct AlbumGroupRow: View {
    static let disclosureWidth: CGFloat = 16
    static let itemSpacing: CGFloat = 14
    static let coverInset = disclosureWidth + itemSpacing

    let group: AlbumQueueGroup
    let collapsed: Bool
    let toggle: () -> Void
    let onRemove: () -> Void
    @ViewState private var hovering = false
    var body: some View {
        HStack(spacing: Self.itemSpacing) {
            Button(action: toggle) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.caption.bold()).frame(width: Self.disclosureWidth)
            }.buttonStyle(.borderless).help(collapsed ? "Развернуть альбом" : "Свернуть альбом")
            CoverView(url: group.album?.image?.url)
            VStack(alignment: .leading, spacing: 4) {
                Text(group.album?.displayTitle ?? "Альбом").font(.body.weight(.semibold)).lineLimit(1)
                Text("\(group.artist) · " + L10n.format("%ld / %ld ready", group.doneCount, group.jobs.count))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 5) {
                HStack(spacing: 6) {
                    if group.isDownloading, group.speed > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(group.speed), countStyle: .binary) + "/с")
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Group {
                        if group.isDownloading {
                            Text("Загрузка альбома")
                        } else if group.doneCount == group.jobs.count {
                            Text("Готово")
                        } else {
                            Text(L10n.trackCount(group.jobs.count))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(group.isDownloading ? Color.primary : Color.secondary)
                }
                if group.isDownloading {
                    ProgressView(value: group.progress).frame(width: 110)
                }
            }.frame(minWidth: 105)
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "xmark.circle.fill").font(.title3)
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary)
            .padding(.trailing, 8)
            .opacity(hovering ? 1 : 0)
            .help("Удалить альбом из очереди")
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { toggle() }
        .onHover { hovering = $0 }
    }
}

struct CoverView: View {
    static let size: CGFloat = 46
    let url: URL?
    var body: some View {
        AsyncImage(url: url) { image in image.resizable().scaledToFill() } placeholder: {
            ZStack { Color.secondary.opacity(0.1); Image(systemName: "music.note").foregroundStyle(.secondary) }
        }.frame(width: Self.size, height: Self.size).clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct SearchView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        List {
            if store.isSearching {
                ProgressView("Поиск…")
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if let raw = store.searchResults {
                let result = raw.sorted(by: store.searchSort, ascending: store.searchSortAscending)
                if result.isEmpty {
                    ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass",
                                           description: Text("Попробуйте изменить запрос."))
                        .frame(maxWidth: .infinity, minHeight: 300)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    if let albums = result.albums, !albums.items.isEmpty {
                        Section {
                            ForEach(albums.items) { album in
                                SearchRow(title: album.displayTitle, subtitle: album.searchSubtitle, cover: album.image?.url,
                                          isAdded: store.isAlbumQueued(album)) {
                                    if store.isAlbumQueued(album) {
                                        store.removeAlbum(album)
                                    } else {
                                        store.addLinks("https://play.qobuz.com/album/\(album.id)", openQueue: false)
                                    }
                                }
                            }
                            loadMoreRow(.albums, result: result)
                        } header: {
                            SearchSectionHeader("Альбомы")
                        }
                    }
                    if let tracks = result.tracks, !tracks.items.isEmpty {
                        Section {
                            ForEach(tracks.items) { track in
                                SearchRow(title: track.displayTitle, subtitle: track.artistName, cover: track.album?.image?.url,
                                          isAdded: store.isTrackQueued(track)) {
                                    if store.isTrackQueued(track) {
                                        store.removeTrack(track)
                                    } else {
                                        store.addLinks("https://play.qobuz.com/track/\(track.id)", openQueue: false)
                                    }
                                }
                            }
                            loadMoreRow(.tracks, result: result)
                        } header: {
                            SearchSectionHeader("Треки")
                        }
                    }
                    if let artists = result.artists, !artists.items.isEmpty {
                        Section {
                            ForEach(artists.items) { artist in
                                SearchRow(title: artist.name ?? L10n.string("Исполнитель"), subtitle: L10n.string("Выбрать релизы"), cover: artist.image?.url) {
                                    if let id = artist.id { store.releaseLink = try? QobuzLink("https://play.qobuz.com/artist/\(id)") }
                                }
                            }
                            loadMoreRow(.artists, result: result)
                        } header: {
                            SearchSectionHeader("Исполнители")
                        }
                    }
                    if let playlists = result.playlists, !playlists.items.isEmpty {
                        Section {
                            ForEach(playlists.items) { playlist in
                                SearchRow(title: playlist.name, subtitle: L10n.trackCount(playlist.tracks_count ?? 0), cover: nil,
                                          isAdded: store.isPlaylistQueued(playlist)) {
                                    if store.isPlaylistQueued(playlist) {
                                        store.removePlaylist(playlist)
                                    } else {
                                        store.addLinks("https://play.qobuz.com/playlist/\(playlist.id)", openQueue: false)
                                    }
                                }
                            }
                            loadMoreRow(.playlists, result: result)
                        } header: {
                            SearchSectionHeader("Плейлисты")
                        }
                    }
                    if let labels = result.labels, !labels.items.isEmpty {
                        Section {
                            ForEach(labels.items) { label in
                                SearchRow(title: label.name ?? L10n.string("Лейбл"), subtitle: L10n.string("Выбрать релизы"), cover: label.image?.url) {
                                    if let id = label.id { store.releaseLink = try? QobuzLink("https://play.qobuz.com/label/\(id)") }
                                }
                            }
                            loadMoreRow(.labels, result: result)
                        } header: {
                            SearchSectionHeader("Лейблы")
                        }
                    }
                }
            } else {
                ContentUnavailableView("Найдите следующий альбом", systemImage: "magnifyingglass",
                                       description: Text("Результаты можно добавить в очередь кнопкой «+», а каталог исполнителя или лейбла — выбрать перед добавлением."))
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .listSectionSeparator(.hidden)
        .disabled(store.isResolving)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func loadMoreRow(_ type: CatalogSearchType, result: SearchResults) -> some View {
        if result.canLoadMore(type) {
            let page = result.pagination(for: type)
            Button {
                store.loadMore(type)
            } label: {
                HStack {
                    if store.isLoadingMore { ProgressView().controlSize(.small) }
                    Text(L10n.format("Show more (%ld of %ld)", page.count, page.total))
                }
            }.buttonStyle(.link).disabled(store.isLoadingMore)
        }
    }
}

private struct SearchSectionHeader: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
            Text(LocalizedStringKey(title))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .padding(.bottom, 4)
        }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
    }
}

private struct SearchToolbar: ViewModifier {
    @ObservedObject var store: AppStore

    func body(content: Content) -> some View {
        if store.section == .search {
            content
                .searchable(text: $store.searchQuery, placement: .toolbarPrincipal,
                            prompt: Text("Исполнитель, альбом или трек"))
                .onSubmit(of: .search) { store.search(store.searchQuery) }
                .onChange(of: store.searchQuery) { _, value in
                    if value.isEmpty { store.search("") }
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        SearchSortMenu(store: store)
                    }
                }
        } else {
            content
        }
    }
}

private struct SearchSortMenu: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Menu {
            Picker("Сортировка", selection: $store.searchSort) {
                ForEach(SearchSort.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
            }
            Divider()
            Picker("Порядок", selection: $store.searchSortAscending) {
                Text("По возрастанию").tag(true)
                Text("По убыванию").tag(false)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .menuIndicator(.hidden)
        .help("Сортировка результатов")
        .accessibilityLabel("Сортировка результатов")
    }
}

private extension FavoritesType {
    var symbol: String {
        switch self {
        case .albums: "square.stack"
        case .tracks: "music.note"
        case .artists: "music.mic"
        case .labels: "building.2"
        }
    }
}

struct FavoritesView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                if store.favorites == nil, !store.isLoadingFavorites { store.loadFavorites() }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Раздел", selection: Binding(get: { store.favoritesType }, set: { store.setFavoritesType($0) })) {
                        ForEach(FavoritesType.allCases) { type in
                            Label(LocalizedStringKey(type.title), systemImage: type.symbol)
                                .labelStyle(.iconOnly)
                                .tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .help("Раздел избранного")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { store.loadFavorites() } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isLoadingFavorites || store.isResolving)
                    .help("Обновить")
                    .accessibilityLabel("Обновить избранное")
                }
                if store.favoritesType == .albums || store.favoritesType == .tracks {
                    ToolbarItem(placement: .primaryAction) {
                        Button { store.addAllFavorites() } label: {
                            Image(systemName: "plus")
                        }
                        .disabled(store.isResolving || (store.favorites?.pagination(for: store.favoritesType).count ?? 0) == 0)
                        .help("Добавить всё в очередь")
                        .accessibilityLabel("Добавить всё в очередь")
                    }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        List {
            if store.isLoadingFavorites {
                ProgressView("Загрузка избранного…")
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else if let favorites = store.favorites {
                let count = favorites.pagination(for: store.favoritesType).count
                if count == 0 {
                    ContentUnavailableView("В избранном пока пусто", systemImage: "heart",
                                           description: Text("Добавляйте альбомы, треки, исполнителей и лейблы в избранное на сайте Qobuz."))
                        .frame(maxWidth: .infinity, minHeight: 300)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    rows(favorites)
                    if favorites.canLoadMore(store.favoritesType) {
                        let page = favorites.pagination(for: store.favoritesType)
                        Button {
                            store.loadMoreFavorites()
                        } label: {
                            HStack {
                                if store.isLoadingMoreFavorites { ProgressView().controlSize(.small) }
                                Text(L10n.format("Show more (%ld of %ld)", page.count, page.total))
                            }
                        }.buttonStyle(.link).disabled(store.isLoadingMoreFavorites)
                    }
                }
            } else {
                ContentUnavailableView("Избранное Qobuz", systemImage: "heart",
                                       description: Text("Здесь появятся альбомы, треки, исполнители и лейблы из вашей библиотеки Qobuz."))
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .disabled(store.isResolving)
    }

    @ViewBuilder
    private func rows(_ favorites: Favorites) -> some View {
        switch store.favoritesType {
        case .albums:
            ForEach(favorites.albums?.items ?? []) { album in
                SearchRow(title: album.displayTitle, subtitle: album.searchSubtitle, cover: album.image?.url,
                          isAdded: store.isAlbumQueued(album)) {
                    if store.isAlbumQueued(album) {
                        store.removeAlbum(album)
                    } else {
                        store.addAlbums([album.id.value], openQueue: false)
                    }
                }
            }
        case .tracks:
            ForEach(favorites.tracks?.items ?? []) { track in
                SearchRow(title: track.displayTitle, subtitle: track.artistName, cover: track.album?.image?.url,
                          isAdded: store.isTrackQueued(track)) {
                    if store.isTrackQueued(track) {
                        store.removeTrack(track)
                    } else {
                        store.addLinks("https://play.qobuz.com/track/\(track.id)", openQueue: false)
                    }
                }
            }
        case .artists:
            ForEach(favorites.artists?.items ?? []) { artist in
                SearchRow(title: artist.name ?? L10n.string("Исполнитель"), subtitle: L10n.string("Выбрать релизы"), cover: artist.image?.url) {
                    if let id = artist.id { store.releaseLink = try? QobuzLink("https://play.qobuz.com/artist/\(id)") }
                }
            }
        case .labels:
            ForEach(favorites.labels?.items ?? []) { label in
                SearchRow(title: label.name ?? L10n.string("Лейбл"), subtitle: L10n.string("Выбрать релизы"), cover: label.image?.url) {
                    if let id = label.id { store.releaseLink = try? QobuzLink("https://play.qobuz.com/label/\(id)") }
                }
            }
        }
    }
}

private extension Album {
    var searchSubtitle: String {
        var details = [artist?.name]
        if let releaseDate = release_date_original, releaseDate.count >= 4 {
            details.append(String(releaseDate.prefix(4)))
        }
        if let tracksCount = tracks_count {
            details.append(Self.localizedTrackCount(tracksCount))
        }
        if let mediaCount = media_count, mediaCount > 1 {
            details.append("\(mediaCount) CD")
        }
        details.append(label?.name)
        return details.compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    static func localizedTrackCount(_ count: Int) -> String {
        L10n.trackCount(count)
    }
}

struct SearchRow: View {
    let title: String
    let subtitle: String
    let cover: URL?
    var isAdded = false
    let add: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            CoverView(url: cover)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button(action: add) {
                Image(systemName: isAdded ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.title)
                    .foregroundStyle(isAdded ? Color.green : Color.accentColor)
            }
            .buttonStyle(.borderless)
            .padding(.trailing, 10)
            .help(isAdded ? "Убрать из очереди" : "Добавить в очередь")
            .accessibilityLabel(isAdded ? "Убрать из очереди" : "Добавить в очередь")
        }
        .padding(.leading, 8)
        .padding(.vertical, 6)
    }
}

struct PreferencesView: View {
    @EnvironmentObject private var store: AppStore

    private var tagColumns: [[TagField]] {
        let fields = TagField.allCases
        let size = max(1, (fields.count + 2) / 3)
        var columns = stride(from: 0, to: fields.count, by: size).map {
            Array(fields[$0..<min($0 + size, fields.count)])
        }
        while columns.count < 3 { columns.append([]) }
        return columns
    }

    @ViewBuilder
    private func languageMenuLabel(_ language: AppLanguage) -> some View {
        if store.language == language {
            Label(LocalizedStringKey(language.displayName), systemImage: "checkmark")
        } else {
            Text(LocalizedStringKey(language.displayName))
        }
    }

    private func tagColumn(_ fields: [TagField]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(fields) { field in
                Toggle(LocalizedStringKey(field.title), isOn: Binding(get: { store.options.tags.enabled.contains(field) }, set: { enabled in
                    if enabled { store.options.tags.enabled.insert(field) } else { store.options.tags.enabled.remove(field) }
                }))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        Form {
                Section("Загрузки") {
                    LabeledContent("Папка") {
                        Text(store.downloadFolder).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        Button("Выбрать…") { store.chooseFolder() }
                    }
                    Picker("Качество", selection: $store.quality) { ForEach(AudioQuality.allCases) { Text(LocalizedStringKey($0.title)).tag($0) } }
                    Picker("Протокол", selection: $store.options.streamProtocol) { ForEach(StreamProtocol.allCases) { Text(LocalizedStringKey($0.title)).tag($0) } }
                    Toggle("Пропускать существующие файлы", isOn: $store.skipExisting)
                    Toggle("Отдельные папки CD для многодисковых альбомов", isOn: $store.options.discSubfolders)
                    Toggle("Сохранять обложку отдельным файлом", isOn: $store.saveCover)
                    Picker("Размер обложки", selection: $store.options.coverSize) { ForEach(CoverSize.allCases) { Text(LocalizedStringKey($0.title)).tag($0) } }
                    Toggle("Загружать буклеты и приложения к альбому", isOn: $store.options.saveGoodies)
                    Toggle("Создавать .missing для недоступных треков", isOn: $store.options.missingMarkers)
                    Toggle("Уведомлять о завершении очереди", isOn: $store.notificationsEnabled)
                }.disabled(store.isRunning)
                Section("Имена папок и файлов") {
                    Picker("Шаблон папки", selection: $store.options.folderTemplate) {
                        ForEach(DownloadOptions.folderPresets, id: \.self) { Text($0).tag($0) }
                        if !DownloadOptions.folderPresets.contains(store.options.folderTemplate) { Text("Свой шаблон").tag(store.options.folderTemplate) }
                    }
                    TextField("Папка", text: $store.options.folderTemplate).font(.system(.caption, design: .monospaced))
                    Picker("Шаблон файла", selection: $store.options.fileTemplate) {
                        ForEach(DownloadOptions.filePresets, id: \.self) { Text($0).tag($0) }
                        if !DownloadOptions.filePresets.contains(store.options.fileTemplate) { Text("Свой шаблон").tag(store.options.fileTemplate) }
                    }
                    TextField("Файл", text: $store.options.fileTemplate).font(.system(.caption, design: .monospaced))
                    Stepper(L10n.format("Name length: %ld bytes", store.options.maxNameBytes), value: $store.options.maxNameBytes, in: 32...220, step: 10)
                    Text("Поля: {albumArtist}, {artist}, {album}, {albumID}, {title}, {track:02}, {disc}, {year}, {quality}. Символ / разделяет папки.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let first = store.jobs.first {
                        Text(FileNaming.destination(for: first.item, root: URL(fileURLWithPath: store.downloadFolder), quality: store.quality, options: store.options).path)
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }.disabled(store.isRunning)
                Section("Теги") {
                    HStack(alignment: .top, spacing: 28) {
                        tagColumn(tagColumns[0])
                        Divider().frame(maxHeight: .infinity)
                        tagColumn(tagColumns[1])
                        Divider().frame(maxHeight: .infinity)
                        tagColumn(tagColumns[2])
                    }
                    Toggle("Объединять несколько исполнителей в строку", isOn: $store.options.tags.mergePerformers)
                    TextField("Разделитель списка", text: $store.options.tags.listSeparator)
                    TextField("Последний разделитель", text: $store.options.tags.lastSeparator)
                    TextField("Комментарий", text: $store.options.tags.comment).disabled(!store.options.tags.enabled.contains(.comment))
                    Text("FLAC: Vorbis Comment. MP3: ID3v2.4 с Unicode. Аудио не перекодируется.").font(.caption).foregroundStyle(.secondary)
                }.disabled(store.isRunning)
                Section("Интерфейс") {
                    LabeledContent("Язык") {
                        Menu {
                            Button { store.language = .automatic } label: {
                                languageMenuLabel(.automatic)
                            }
                            Divider()
                            ForEach(AppLanguage.supported) { language in
                                Button { store.language = language } label: {
                                    languageMenuLabel(language)
                                }
                            }
                        } label: {
                            Text(LocalizedStringKey(store.language.displayName))
                        }
                        .help("Язык интерфейса")
                    }
                    Picker("Тема", selection: $store.theme) { ForEach(AppTheme.allCases) { Text(LocalizedStringKey($0.title)).tag($0) } }
                    Toggle("Показывать подробности треков", isOn: $store.options.showDetails)
                }
                Section("Сохранённые аккаунты") {
                    ForEach(store.savedAccounts, id: \.userID) { account in
                        HStack {
                            Text(account.displayName)
                            Spacer()
                            Button("Забыть", role: .destructive) { store.forgetAccount(account) }
                        }
                    }
                    Text("Сессии хранятся в Связке ключей. Для входа в другой аккаунт откройте «Сменить аккаунт».")
                        .font(.caption).foregroundStyle(.secondary)
                }.disabled(store.isRunning || store.isResolving)
                Section("О приложении") {
                    LabeledContent("Версия", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev") · macOS arm64")
                    LabeledContent("Ссылка для браузера", value: "qbdLX://add?url=<ссылка Qobuz>")
                    Text("This application uses the Qobuz API but is not certified by Qobuz.").font(.caption).foregroundStyle(.secondary)
                }
        }.formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct LogView: View {
    @EnvironmentObject private var store: AppStore
    var body: some View {
        List {
            if store.logs.isEmpty {
                ContentUnavailableView("Пока нет событий", systemImage: "list.bullet.rectangle")
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(store.logs) { entry in
                    HStack(alignment: .top, spacing: 16) {
                        Text(Self.formatter.string(from: entry.date)).monospacedDigit().foregroundStyle(.secondary)
                        Text(entry.text).foregroundStyle(entry.isError ? .red : .primary).textSelection(.enabled)
                    }.font(.system(.caption, design: .monospaced)).padding(.vertical, 4)
                }
            }
        }
        .listStyle(.inset)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.logs.map { "\(Self.formatter.string(from: $0.date))  \($0.text)" }.joined(separator: "\n"), forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .disabled(store.logs.isEmpty)
                .help("Скопировать всё")
                .accessibilityLabel("Скопировать всё")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.logs.removeAll()
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(store.logs.isEmpty)
                .help("Очистить журнал")
                .accessibilityLabel("Очистить журнал")
            }
        }
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM HH:mm:ss"
        return formatter
    }()
}
