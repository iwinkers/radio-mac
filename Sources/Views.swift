import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 侧边栏导航

enum SidebarTab: String, CaseIterable, Identifiable {
    case discover, radio, fav, noise, library, search
    var id: String { rawValue }

    var title: String {
        switch self {
        case .discover: "发现"
        case .radio: "广播"
        case .fav: "收藏"
        case .noise: "白噪音"
        case .library: "订阅源"
        case .search: "资料库"
        }
    }

    var icon: String {
        switch self {
        case .discover: "globe"
        case .radio: "dot.radiowaves.left.and.right"
        case .fav: "star.fill"
        case .noise: "waveform"
        case .library: "list.star"
        case .search: "magnifyingglass"
        }
    }
}

// MARK: - 根视图

struct RootView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager
    @State private var selected: SidebarTab? = .radio
    @State private var search = ""

    private var trimmedSearch: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var isSearching: Bool { !trimmedSearch.isEmpty }

    private var currentTab: SidebarTab { selected ?? .radio }

    private var visibleStations: [RadioStation] {
        if isSearching { return store.stations(matching: trimmedSearch) }
        switch currentTab {
        case .discover: return store.stations
        case .radio: return store.filteredStations()
        case .fav: return store.favStations
        case .noise: return []
        case .library: return []
        case .search: return []
        }
    }

    private var listTitle: String {
        if isSearching { return "搜索“\(trimmedSearch)”" }
        return currentTab.title
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selected, search: $search)
                .navigationSplitViewColumnWidth(246)
        } detail: {
            ZStack(alignment: .bottom) {
                detailView
                if player.current != nil {
                    PlayerBar()
                }
            }
            .background(GlassBackground().ignoresSafeArea())
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onOpenURL { url in
            guard url.scheme == "youngmisterradio", url.host == "play" else { return }
            let comp = URLComponents(url: url, resolvingAgainstBaseURL: false)
            guard let id = comp?.queryItems?.first(where: { $0.name == "id" })?.value,
                  let station = store.stations.first(where: { $0.id == id }) else { return }
            player.play(station)
        }
    }

    @ViewBuilder
    private var detailView: some View {
        if isSearching {
            StationListView(stations: visibleStations)
                .navigationTitle("")
                .overlay {
                    if visibleStations.isEmpty {
                        ContentUnavailableView {
                            Label("没有匹配的电台", systemImage: "dot.radiowaves.left.and.right")
                        } description: {
                            Text("换个关键词，按名称、分类或标签再试试。")
                        }
                    }
                }
        } else {
            switch currentTab {
            case .discover: DiscoverTabView(selection: $selected)
            case .radio: RadioTabView()
            case .fav: FavTabView()
            case .noise: NoiseTabView()
            case .library: LibraryTabView()
            case .search: SearchTabView()
            }
        }
    }
}

// MARK: - 侧边栏

struct SidebarView: View {
    @EnvironmentObject private var store: RadioStore
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: SidebarTab?
    @Binding var search: String
    @FocusState private var searchFocused: Bool
    @AppStorage("sidebarOpacity") private var sidebarOpacity = 0.5

    /// 实底板颜色：深色取更沉的深炭、浅色取窗口底色；与材料拉开色差，避免滑杆两端看不出区别。
    private var sidebarSolidColor: Color {
        colorScheme == .dark
            ? Color(NSColor(red: 0.085, green: 0.085, blue: 0.095, alpha: 1))
            : Color(NSColor.windowBackgroundColor)
    }

    var body: some View {
        VStack(spacing: 0) {
            BrandHeader()
            searchField
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            sidebarList
        }
        .background(
            ZStack {
                // 底层玻璃材料：实底程度越高越淡出，让桌面不再透进来
                SidebarMaterial()
                    .opacity(1 - sidebarOpacity)
                // 实色板：随实底程度显现，盖住材料透出的桌面/壁纸
                sidebarSolidColor
                    .opacity(sidebarOpacity)
            }
            .ignoresSafeArea(.container, edges: .top)
        )
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                searchFocused = true
            }
        }
    }

    private var sidebarList: some View {
        List(selection: $selection) {
            ForEach(SidebarTab.allCases) { tab in
                SidebarRow(
                    symbol: tab.icon,
                    title: tab.title,
                    count: count(for: tab),
                    isHighlighted: selection == tab,
                    isWindowKey: controlActiveState == .key
                )
                .tag(tab)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 2, for: .scrollContent)
    }

    private func count(for tab: SidebarTab) -> Int {
        switch tab {
        case .discover, .radio, .noise, .library, .search: return 0
        case .fav: return store.favs.count
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索电台、分类或标签", text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($searchFocused)
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .modifier(GlassCapsule())
    }
}

// MARK: - 玻璃胶囊底

struct GlassCapsule: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    /// 启用更清透的玻璃（.clear），用于底部悬浮播放栏；搜索框等保留标准 regular。
    var clear: Bool = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let glass = (clear ? Glass.clear : Glass.regular).interactive()
            content
                .glassEffect(glass, in: .capsule)
                .overlay(
                    Capsule().strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.07),
                        lineWidth: 0.8
                    )
                )
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.8))
        }
    }
}

// 筛选胶囊：未选中为液态玻璃，选中为强调色实心
struct ChipGlass: ViewModifier {
    let on: Bool
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if on {
            content
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay(
                    Capsule().strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.07),
                        lineWidth: 0.8
                    )
                )
        } else {
            content
                .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.8))
        }
    }
}

struct SidebarRow: View {
    let symbol: String
    let title: String
    var count: Int = 0
    var isHighlighted: Bool = false
    var isWindowKey: Bool = true

    private var iconColor: AnyShapeStyle {
        if isHighlighted {
            return isWindowKey ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.accentColor)
        }
        return AnyShapeStyle(Color.accentColor)
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(iconColor)
                .frame(width: 22)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 6)
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.secondary.opacity(0.16)))
            }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }
}

struct BrandHeader: View {
    @EnvironmentObject private var store: RadioStore
    @ObservedObject private var cloudSync = CloudSync.shared

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.6"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }

    private var syncIcon: String {
        switch cloudSync.state {
        case .syncing: return "arrow.triangle.2.circlepath"
        case .error: return "exclamationmark.icloud"
        default: return "cloud"
        }
    }

    private var syncColor: Color {
        switch cloudSync.state {
        case .error: return .red
        case .unavailable: return .secondary
        case .idle: return .secondary
        default: return .blue
        }
    }

    private var syncTip: String {
        switch cloudSync.state {
        case .unavailable: return "iCloud 不可用"
        case .idle: return "iCloud 同步就绪"
        case .syncing: return "正在同步…"
        case .synced: return "已同步到 iCloud"
        case .error: return "同步失败"
        }
    }

    var body: some View {
        HStack(spacing: 11) {
            Button {
                SettingsWindowController.shared.show()
            } label: {
                BrandIcon(size: 40)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("设置")
            VStack(alignment: .leading, spacing: 2) {
                Text("少年先生的电台")
                    .font(.system(size: 19.5, weight: .semibold))
                HStack(spacing: 5) {
                    Button {
                        Updater.shared.checkForUpdates(interactive: true)
                    } label: {
                        Text(versionText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("检查更新")
                    Button { Task { await store.refreshAll() } } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("刷新订阅电台与节目单")
                    .disabled(store.isBusy)
                    Button { store.syncNow() } label: {
                        Image(systemName: syncIcon)
                            .font(.system(size: 12))
                            .foregroundStyle(syncColor)
                    }
                    .buttonStyle(.borderless)
                    .help(syncTip)
                    .disabled(cloudSync.state == .syncing)
                }
            }
            .frame(height: 40)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.top, -5)
        .padding(.bottom, 8)
    }
}

struct BrandIcon: View {
    var size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var image: NSImage? {
        let name = colorScheme == .dark ? "AppIconDark" : "AppIconLight"
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }

    var body: some View {
        Image(nsImage: image ?? NSImage())
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
    }
}

// MARK: - 通用电台列表

struct StationListView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager
    let stations: [RadioStation]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(store.grouped(stations), id: \.name) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(group.name) · \(group.items.count)")
                            .font(.subheadline).fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                        LazyVStack(spacing: 0) {
                            StationRows(items: group.items)
                        }
                        // 与应用搭一致：行直接落在窗口灰玻璃底上，不再垫一层纯白卡片
                        .background(Color.clear)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(.container, edges: .top)
        .contentMargins(.top, 20, for: .scrollContent)
        .scrollContentBackground(.hidden)
    }
}

// 一组电台行（不含滚动容器，便于在 DisclosureGroup 内复用）
struct StationRows: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager
    let items: [RadioStation]

    var body: some View {
        ForEach(items) { station in
            StationRow(
                station: station,
                playing: player.current?.id == station.id,
                fav: store.favs.contains(station.id),
                onTap: { player.play(station) },
                onFav: { store.toggleFav(station) })
            if station.id != items.last?.id {
                Divider().padding(.leading, 70)
            }
        }
    }
}

// MARK: - 发现页（复刻 COOL Radio 版式）

struct DiscoverTabView: View {
    @EnvironmentObject private var store: RadioStore
    @Binding var selection: SidebarTab?

    var body: some View {
        let sections = store.discoverSections()
        let live = sections.live
        let upcoming = sections.upcoming
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                freshSection
                if !live.isEmpty { liveSection(live) }
                if !upcoming.isEmpty { upcomingSection(upcoming) }
            }
            .padding(.horizontal, 24)
            .padding(.top, 0)
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(.container, edges: .top)
        .contentMargins(.top, 20, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .navigationTitle("")
    }

    private var freshSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "新鲜上线", showsChevron: true)
            HorizontalCarousel {
                HStack(spacing: 16) {
                    ForEach(store.latestStations(12)) { station in
                        StationCard(station: station)
                            .frame(width: 150)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 188)
        }
    }

    private func liveSection(_ entries: [StationEPG]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "正在直播", showsChevron: true)
            HorizontalCarousel {
                HStack(spacing: 16) {
                    ForEach(entries) { e in
                        StationCard(station: e.station, subtitle: e.cur?.title)
                            .frame(width: 150)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 188)
        }
    }

    private func upcomingSection(_ entries: [StationEPG]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "即将播出", showsChevron: true)
            HorizontalCarousel {
                HStack(spacing: 16) {
                    ForEach(entries) { e in
                        StationCard(station: e.station, subtitle: e.next?.title)
                            .frame(width: 150)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 188)
        }
    }
}

// MARK: - 资料库页（原搜索页，复刻 COOL Radio 版式）

enum SearchSegment: String, CaseIterable, Identifiable {
    case type, scene, region
    var id: String { rawValue }

    var title: String {
        switch self {
        case .type: "类型"
        case .scene: "场景"
        case .region: "地区"
        }
    }
}

struct SearchCategory: Identifiable {
    let key: String
    let title: String
    let stations: [RadioStation]
    var id: String { key }
}

struct SearchTabView: View {
    @EnvironmentObject private var store: RadioStore
    @State private var segment: SearchSegment = .type
    @State private var selected: SearchCategory?
    /// 分类分桶缓存：仅在切换分段或电台列表版本变化时重算，避免每次界面刷新全量遍历分桶。
    @State private var cachedCategories: [SearchCategory] = []
    @State private var cachedSegment: SearchSegment?
    @State private var cachedVersion: Int = -1

    private var categories: [SearchCategory] {
        if cachedSegment == segment, cachedVersion == store.stationsVersion {
            return cachedCategories
        }
        let result = buildCategories()
        cachedCategories = result
        cachedSegment = segment
        cachedVersion = store.stationsVersion
        return result
    }

    private func buildCategories() -> [SearchCategory] {
        var order: [String] = []
        var map: [String: [RadioStation]] = [:]
        for s in store.stations {
            let raw: String
            switch segment {
            case .type:
                raw = s.codec.trimmingCharacters(in: .whitespaces).isEmpty ? "其它" : s.codec.uppercased()
            case .scene:
                raw = s.group.isEmpty ? "其它" : s.group
            case .region:
                raw = s.tags.isEmpty ? "其它" : s.tags
            }
            if map[raw] == nil { order.append(raw) }
            map[raw, default: []].append(s)
        }
        return order.map { SearchCategory(key: "\(segment.rawValue):\($0)", title: $0, stations: map[$0] ?? []) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                segmentedBar
                grid
            }
            .padding(.horizontal, 24)
            .padding(.top, 0)
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(.container, edges: .top)
        .contentMargins(.top, 20, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .navigationTitle("")
    }

    private var header: some View {
        Text("资料库")
            .font(.system(size: 26, weight: .bold))
    }

    private var segmentedBar: some View {
        Picker("分类", selection: $segment) {
            ForEach(SearchSegment.allCases) { seg in
                Text(seg.title).tag(seg)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .font(.system(size: 15, weight: .medium))
        .frame(height: 38)
        .frame(width: 340)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var grid: some View {
        let columns = [GridItem(.flexible(), spacing: 16),
                       GridItem(.flexible(), spacing: 16),
                       GridItem(.flexible(), spacing: 16),
                       GridItem(.flexible(), spacing: 16),
                       GridItem(.flexible(), spacing: 16),
                       GridItem(.flexible(), spacing: 16)]
        return LazyVGrid(columns: columns, spacing: 16) {
            ForEach(categories) { cat in
                SearchCategoryCard(category: cat) {
                    selected = cat
                }
            }
        }
        .overlay {
            if categories.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的分类", systemImage: "magnifyingglass")
                } description: {
                    Text("换个关键词再试试。")
                }
            }
        }
        // 点进分类后在本页替换为列表
        .sheet(item: $selected) { cat in
            SearchCategoryDetail(category: cat)
        }
    }
}

private struct SearchCategoryCard: View {
    let category: SearchCategory
    let onTap: () -> Void

    private static let palette: [Color] = [
        Color(red: 0.86, green: 0.43, blue: 0.45),
        Color(red: 0.87, green: 0.62, blue: 0.27),
        Color(red: 0.62, green: 0.52, blue: 0.78),
        Color(red: 0.45, green: 0.60, blue: 0.85),
        Color(red: 0.55, green: 0.74, blue: 0.50),
        Color(red: 0.85, green: 0.55, blue: 0.62),
        Color(red: 0.55, green: 0.74, blue: 0.80),
        Color(red: 0.76, green: 0.68, blue: 0.45),
        Color(red: 0.72, green: 0.55, blue: 0.72),
        Color(red: 0.56, green: 0.70, blue: 0.86),
    ]

    private var fill: Color {
        let sum = category.key.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Self.palette[abs(sum) % Self.palette.count]
    }

    private var coverLogo: String? {
        category.stations.first { !$0.logo.isEmpty }?.logo
    }

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(fill)
                VStack(alignment: .leading, spacing: 4) {
                    Text(category.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(category.stations.count) 个台")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.82))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(13)
                if let coverLogo {
                    LogoView(url: coverLogo, size: 52, showsBackground: true)
                        .rotationEffect(.degrees(-14))
                        .offset(x: 10, y: 12)
                        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                }
            }
            .aspectRatio(1.55, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

private struct SearchCategoryDetail: View {
    @Environment(\.dismiss) private var dismiss
    let category: SearchCategory

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    Text(category.title)
                        .font(.system(size: 18, weight: .bold))
                    Spacer()
                    Text("\(category.stations.count) 个台")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        StationRows(items: category.stations)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 108)
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("")
        }
    }
}

// MARK: - 发现页子视图

struct SectionHeader: View {
    let title: String
    var showsChevron: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 19, weight: .bold))
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct StationCard: View {
    @EnvironmentObject private var player: PlayerManager
    let station: RadioStation
    /// 外部指定的副标题（如正在播/即将播节目名）；为空时回退到分类。
    var subtitle: String?

    private var isPlaying: Bool { player.current?.id == station.id }

    private var fallback: String {
        station.group.isEmpty ? station.tags : station.group
    }

    private var shownSubtitle: String? {
        if let s = subtitle, !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        return fallback.isEmpty ? nil : fallback
    }

    var body: some View {
        Button {
            player.play(station)
        } label: {
            VStack(spacing: 8) {
                LogoView(url: station.logo, size: 84, showsBackground: false)
                VStack(alignment: .leading, spacing: 3) {
                    Text(station.name)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                        .lineSpacing(2)
                        .foregroundStyle(isPlaying ? Color.accentColor : .primary)
                    if let shownSubtitle {
                        Text(shownSubtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(11)
            .frame(width: 150, height: 188, alignment: .topLeading)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 0.8)
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

// MARK: - 广播页（订阅电台）

/// 广播页宫格画廊卡片：台标在上，名称/地区在下，无卡片底色块，左对齐（对标发现页横向卡片样式）。
struct StationGridCard: View {
    let station: RadioStation
    let playing: Bool
    let fav: Bool
    let onTap: () -> Void
    let onFav: () -> Void

    @EnvironmentObject private var store: RadioStore

    private var subtitle: String {
        let region = station.tags.trimmingCharacters(in: .whitespaces)
        return region.isEmpty ? station.group : region
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                LogoView(url: station.logo, size: 98, showsBackground: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(station.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                        .lineSpacing(2)
                        // 名称区固定两行高度，一行/两行名称的卡片副标题落在同一水平线，避免高低不齐。
                        .frame(minHeight: 36, alignment: .topLeading)
                        .foregroundStyle(playing ? Color.accentColor : .primary)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .contextMenu {
            Button {
                onFav()
            } label: {
                Label(fav ? "取消收藏" : "加入收藏", systemImage: fav ? "star.slash" : "star")
            }
        }
    }
}

/// 广播页分组宫格画廊：按所选维度分组，每组标题 + 自适应网格卡片。
struct StationGridView: View {
    let stations: [RadioStation]
    var dimension: RadioDimension = .region
    var granularity: RegionGranularity = .province

    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 100, maximum: .infinity), spacing: 8)]
    }

    private var groups: [(name: String, items: [RadioStation])] {
        store.grouped(stations, dimension: dimension, granularity: granularity)
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(groups, id: \.name) { group in
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: group.name, showsChevron: true)
                        .padding(.horizontal, 16)
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(group.items) { s in
                            StationGridCard(
                                station: s,
                                playing: player.current?.id == s.id,
                                fav: store.favs.contains(s.id),
                                onTap: { player.play(s) },
                                onFav: { store.toggleFav(s) })
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }
}

struct RadioTabView: View {
    @EnvironmentObject private var store: RadioStore
    @State private var showEmpty = false
    /// 本地持有当前选中订阅源，避免分段控件直接回写 EnvironmentObject 引发的重算抖动；
    /// 选择变化后同步回 store，外部 activeFilter 变化时再回灌。
    @State private var selected: String = ""
    /// 广播页浏览维度：地区 / 类型；地区粒度：国家 / 省份。
    @State private var dimension: RadioDimension = .region
    @State private var granularity: RegionGranularity = .province

    private var dimensionBinding: Binding<String> {
        Binding(get: { dimension.rawValue }, set: { dimension = RadioDimension(rawValue: $0) ?? .region })
    }
    private var granularityBinding: Binding<String> {
        Binding(get: { granularity.rawValue }, set: { granularity = RegionGranularity(rawValue: $0) ?? .province })
    }

    var body: some View {
        let list = store.filteredStations()
        ScrollView {
            VStack(spacing: 12) {
                chips
                groupingBar
                if store.stations.isEmpty {
                    emptyState
                } else if list.isEmpty {
                    Spacer()
                    Text("没有匹配的电台").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    StationGridView(stations: list, dimension: dimension, granularity: granularity)
                }
            }
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(.container, edges: .top)
        .contentMargins(.top, 20, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .navigationTitle("")
        .onAppear {
            selectFirstSubscription()
            selected = store.subs.contains(where: { $0.id == store.activeFilter })
                ? store.activeFilter : (store.subs.first?.id ?? "all")
        }
        .onChange(of: store.activeFilter) { _, nv in
            if store.subs.contains(where: { $0.id == nv }) { selected = nv }
        }
    }

    /// 进入广播页默认选中首个订阅源；仅当当前选中的源已失效（首次进入或被删）时回落首项，不覆盖用户已选。
    private func selectFirstSubscription() {
        guard !store.subs.contains(where: { $0.id == store.activeFilter }) else { return }
        store.activeFilter = store.subs.first?.id ?? "all"
    }

    /// 各订阅源电台数量：store 内随列表缓存，标签内查表 O(1)。
    private var subCount: [String: Int] {
        store.stationCountBySub()
    }

    /// 订阅源切换：AppKit 原生分段控件（NSSegmentedControl），事件走 responder chain，
    /// 不经过 SwiftUI 手势桥接，规避快速连续点击/与 ScrollView 滚动手势竞争时 mouseUp 丢失。
    private var chips: some View {
        HStack {
            PillSegmentedControl(
                selection: $selected,
                items: store.subs.map { sub in
                    (id: sub.id, title: "\(sub.name)  \(subCount[sub.id] ?? 0)")
                }
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .onChange(of: selected) { _, nv in
            store.activeFilter = nv
        }
    }

    /// 浏览维度切换：地区 / 类型；地区维度下再提供 国家 / 省份 粒度切换。
    private var groupingBar: some View {
        HStack(spacing: 12) {
            PillSegmentedControl(
                selection: dimensionBinding,
                items: RadioDimension.allCases.map { (id: $0.rawValue, title: $0.title) }
            )
            if dimension == .region {
                PillSegmentedControl(
                    selection: granularityBinding,
                    items: RegionGranularity.allCases.map { (id: $0.rawValue, title: $0.title) }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 16)
    }
    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 44)).foregroundStyle(.secondary)
            Text("还没有订阅电台").font(.title3).fontWeight(.semibold)
            Text("通过电台列表链接订阅，支持 M3U、PLS、XSPF、ASX 或 JSON，\n节目单可使用 XMLTV 或 JSON 格式。")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            // 占位：订阅入口在「订阅源」页
            Text("在设置里添加订阅源或导入本地列表。").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(60)
    }
}

// MARK: - 收藏页

struct FavTabView: View {
    @EnvironmentObject private var store: RadioStore

    var body: some View {
        VStack(spacing: 0) {
            if store.favStations.isEmpty {
                emptyState
            } else {
                sortChips
                FavList(stations: store.orderedFavStations)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .navigationTitle("")
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "star.fill")
                .font(.system(size: 44)).foregroundStyle(.secondary)
            Text("还没有收藏电台").font(.title3).fontWeight(.semibold)
            Text("在广播列表里把喜欢的电台收藏到这里。")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(60)
    }

    private var sortChips: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Text("手动排序").font(.system(size: 15, weight: .semibold))
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 18).padding(.vertical, 11)
            .foregroundStyle(.white)
            .background { Capsule().fill(Color.accentColor) }
            .modifier(ChipGlass(on: true))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }
}

/// 收藏页可重排行列表；仅悬停在左侧手柄处启用拖拽，避免与行内播放/收藏按钮手势冲突。
struct FavList: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager
    let stations: [RadioStation]

    var body: some View {
        List {
            ForEach(stations) { station in
                FavRow(station: station,
                       playing: player.current?.id == station.id,
                       onTap: { player.play(station) },
                       onFav: { store.toggleFav(station) })
            }
            .onMove(perform: store.moveFav)
        }
        .listStyle(.plain)
        .ignoresSafeArea(.container, edges: .top)
        .contentMargins(.top, 20, for: .scrollContent)
        .contentMargins(.bottom, 108, for: .scrollContent)
        .scrollContentBackground(.hidden)
    }
}

private struct FavRow: View {
    @EnvironmentObject private var store: RadioStore
    let station: RadioStation
    let playing: Bool
    let onTap: () -> Void
    let onFav: () -> Void
    @State private var handleHover = false

    private var subtitle: String {
        let br = station.bitrate.trimmingCharacters(in: .whitespaces)
        let bitratePart = (br.isEmpty || br == "0") ? "" : br + " kbps"
        return [station.codec, bitratePart, station.tags]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var epgLine: String {
        let (cur, next) = store.currentNext(for: station)
        if let cur {
            var t = "正在播放：\(cur.title)"
            if let next { t += "　接着：\(next.title)" }
            return t
        }
        return ""
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .onHover { handleHover = $0 }
            LogoView(url: station.logo, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(station.name)
                    .font(.headline).lineLimit(1)
                    .foregroundStyle(playing ? Color.accentColor : .primary)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if !epgLine.isEmpty {
                    Text(epgLine).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer()
            Button(action: onFav) {
                Image(systemName: "star.fill").foregroundStyle(.orange)
            }
            .buttonStyle(.plain)
            .focusable(false)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .moveDisabled(!handleHover)
    }
}

// MARK: - 白噪音页

struct NoiseTabView: View {
    @EnvironmentObject private var noise: NoiseEngine
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var sleep: SleepTimer

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text("本地合成，无需联网，可持续循环播放。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                if noise.active != nil {
                    HStack(spacing: 10) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        Slider(value: $noise.volume, in: 0...1)
                        Text("\(Int(noise.volume * 100))%")
                            .font(.system(size: 12.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .modifier(GlassCapsule())
                    .padding(.horizontal, 16)
                }
                HStack(spacing: 10) {
                    Image(systemName: "clock.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                    if sleep.isActive {
                        Text("剩余 \(sleep.remainingText)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            sleep.cancel()
                        } label: {
                            Image(systemName: "xmark.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                    } else {
                        Text("睡眠定时")
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 8) {
                            ForEach(SleepTimer.presets, id: \.self) { min in
                                Button {
                                    sleep.start(minutes: min)
                                } label: {
                                    Text("\(min)′")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .modifier(GlassCapsule())
                .padding(.horizontal, 16)
                ForEach(NoiseType.allCases) { type in
                    NoiseRow(type: type,
                             playing: noise.active == type,
                             onTap: { start(type) })
                }
            }
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(.container, edges: .top)
        .navigationTitle("")
        .scrollContentBackground(.hidden)
    }

    private func start(_ type: NoiseType) {
        player.stop()
        noise.play(type)
    }
}

private struct NoiseRow: View {
    let type: NoiseType
    let playing: Bool
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 46, height: 46)
                Image(systemName: type.systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(type.title)
                    .font(.headline).lineLimit(1)
                    .foregroundStyle(playing ? Color.accentColor : .primary)
                Text(type.desc)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Button { onTap() } label: {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

// MARK: - 订阅源页（原资料库）

struct LibraryTabView: View {
    @EnvironmentObject private var store: RadioStore
    @State private var editTarget: Subscription?
    @State private var deleteTarget: Subscription?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                subscriptionSection
            }
            .padding(.top, 0)
            .padding(.horizontal, 16)
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(.container, edges: .top)
        .contentMargins(.top, 20, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .navigationTitle("")
        .sheet(item: $editTarget) { sub in
            SubscriptionSettingsSheet(sub: sub)
        }
        .alert("删除订阅", item: $deleteTarget) { target in
            Button("删除", role: .destructive) {
                store.removeSub(target)
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: { target in
            Text("删除订阅「\(target.name)」及其电台？")
        }
    }

    private var subscriptionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("订阅源 · \(store.subs.count)")
                    .font(.subheadline).fontWeight(.semibold)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            VStack(spacing: 12) {
                ForEach(store.subs) { sub in
                    SubscriptionRowView(
                        sub: sub,
                        onRefresh: { Task { await store.refreshSub(sub) } },
                        onRename: { editTarget = sub },
                        onDelete: { deleteTarget = sub })
                }
            }
        }
    }
}

// MARK: - 播放器底栏

struct PlayerBar: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var sleep: SleepTimer

    private var epgLine: String {
        guard let s = player.current else { return "" }
        let (cur, next) = store.currentNext(for: s)
        if let cur {
            var t = cur.title
            if let next { t += "　接着：\(next.title)" }
            return t
        }
        return "直播中"
    }

    var body: some View {
        HStack(spacing: 12) {
            LogoView(url: player.current?.logo ?? "", size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.name ?? "未在播放")
                    .font(.headline).lineLimit(1)
                Text(epgLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if sleep.isActive {
                Label(sleep.remainingText, systemImage: "clock.fill")
                    .monospacedDigit()
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Button {
                if let s = player.current { store.toggleFav(s) }
            } label: {
                Image(systemName: store.favs.contains(player.current?.id ?? "") ? "star.fill" : "star")
                    .foregroundStyle(store.favs.contains(player.current?.id ?? "") ? .orange : .secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary)
                Slider(value: $player.volume, in: 0...1).frame(width: 90)
            }
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .modifier(GlassCapsule(clear: true))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - 订阅源行

struct SubscriptionRowView: View {
    let sub: Subscription
    let onRefresh: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(sub.name).font(.headline).lineLimit(1)
                Text(statusText).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if sub.status == "error" {
                    Text(sub.error).font(.caption).foregroundStyle(.red).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                actionButton("arrow.clockwise", help: "刷新", action: onRefresh)
                actionButton("pencil", help: "编辑", action: onRename)
                actionButton("trash", help: "删除", destructive: true, action: onDelete)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white.opacity(hovering ? 0.06 : 0))
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hovering = $0 }
    }

    private func actionButton(_ symbol: String, help: String, destructive: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button { action() } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(destructive ? Color.red.opacity(0.85) : .secondary)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .help(help)
        .focusable(false)
    }

    private var statusText: String {
        sub.lastRefresh.map { "上次更新：\($0.formatted(date: .numeric, time: .shortened))" }
            ?? "尚未更新"
    }
}

// MARK: - 电台行

struct StationRow: View {
    let station: RadioStation
    let playing: Bool
    let fav: Bool
    let onTap: () -> Void
    let onFav: () -> Void

    @EnvironmentObject private var store: RadioStore

    private var subtitle: String {
        let br = station.bitrate.trimmingCharacters(in: .whitespaces)
        let bitratePart = (br.isEmpty || br == "0") ? "" : br + " kbps"
        return [station.codec, bitratePart, station.tags]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var epgLine: String {
        let (cur, next) = store.currentNext(for: station)
        if let cur {
            var t = "正在播放：\(cur.title)"
            if let next { t += "　接着：\(next.title)" }
            return t
        }
        return ""
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                LogoView(url: station.logo, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(station.name)
                        .font(.headline).lineLimit(1)
                        .foregroundStyle(playing ? Color.accentColor : .primary)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !epgLine.isEmpty {
                        Text(epgLine).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }
                Spacer()
                Button(action: onFav) {
                    Image(systemName: fav ? "star.fill" : "star")
                        .foregroundStyle(fav ? .orange : .secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

// MARK: - 图标

struct LogoView: View {
    let url: String
    var size: CGFloat = 46
    var showsBackground: Bool = true
    @State private var image: NSImage?
    @State private var opaque = false

    private var cornerRadius: CGFloat { size * 0.2237 }

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(showsBackground ? Color.white : Color.clear)
            .frame(width: size, height: size)
            .overlay {
                if let image {
                    // 满幅照片/渐变图铺满图标盒并外沿裁圆角；透明底品牌标居中留白
                    if opaque {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .clipped()
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .padding(size * 0.10)
                    }
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onAppear { load() }
            .onChange(of: url) { _, newURL in
                // 复用单元格切台：清掉旧台标，按新 url 重新加载，避免旧图残留。
                image = nil
                load(newURL)
            }
    }

    private func load(_ target: String? = nil) {
        let target = (target ?? self.url).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { image = nil; return }
        if let cached = LogoCache.shared.cachedImage(for: target) {
            image = cached
            opaque = Self.isOpaque(cached)
            return
        }
        LogoCache.shared.load(urlString: target) { [target] img in
            DispatchQueue.main.async {
                // 回调返回时 url 可能已切到别的台，丢弃过期图片，防止旧台标回填到新台。
                guard self.url == target, let img else { return }
                image = img
                opaque = Self.isOpaque(img)
            }
        }
    }

    private static func isOpaque(_ img: NSImage) -> Bool {
        guard let rep = img.representations.first else { return false }
        return !rep.hasAlpha
    }

    private var placeholder: some View {
        Image(systemName: "dot.radiowaves.left.and.right")
            .foregroundStyle(.secondary)
    }
}

// MARK: - 添加订阅弹窗

struct AddSubscriptionSheet: View {
    @EnvironmentObject private var store: RadioStore
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var name = ""
    @State private var epg = ""
    @State private var adding = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("电台列表链接（URL）", text: $url)
                        .textFieldStyle(.roundedBorder)
                    TextField("名称（可选）", text: $name)
                        .textFieldStyle(.roundedBorder)
                } footer: {
                    Text("支持 M3U、PLS、XSPF、ASX 或 JSON 电台列表链接。")
                }
                Section {
                    TextField("节目单地址（可选）", text: $epg)
                        .textFieldStyle(.roundedBorder)
                } header: {
                    Text("节目单")
                } footer: {
                    Text("可选，支持 XMLTV 或 JSON 节目单；若列表本身已自带可留空。")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("订阅电台列表")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        adding = true
                        Task {
                            await store.addSubscription(url: url, name: name, epgUrl: epg)
                            adding = false
                            dismiss()
                        }
                    }
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || adding)
                }
            }
        }
        .frame(width: 520, height: 430)
    }
}

// MARK: - 导入本地列表弹窗

struct ImportLocalSheet: View {
    @EnvironmentObject private var store: RadioStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var epg = ""
    @State private var picked: URL?
    @State private var importing = false

    private var pickedName: String { picked?.lastPathComponent ?? "" }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称（可选）", text: $name)
                        .textFieldStyle(.roundedBorder)
                } footer: {
                    Text("支持 M3U、PLS、XSPF、ASX 或 JSON 电台列表文件。")
                }
                Section {
                    TextField("节目单地址（可选）", text: $epg)
                        .textFieldStyle(.roundedBorder)
                } header: {
                    Text("节目单")
                } footer: {
                    Text("可选，支持 XMLTV 或 JSON 节目单；若列表本身已自带可留空。")
                }
                Section {
                    Button {
                        pickFile()
                    } label: {
                        Label(pickedName.isEmpty ? "选择文件…" : pickedName,
                              systemImage: picked == nil ? "doc.badge.arrow.up" : "checkmark.doc")
                    }
                    .foregroundStyle(picked == nil ? Color.accentColor : .primary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("导入本地列表")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        importing = true
                        Task {
                            if let picked {
                                await store.addLocalSubscription(fileURL: picked, name: name, epgUrl: epg)
                            }
                            importing = false
                            dismiss()
                        }
                    }
                    .disabled(picked == nil || importing)
                }
            }
        }
        .frame(width: 520, height: 430)
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["m3u", "m3u8", "pls", "xspf", "asx", "json", "asf", "xml"]
            .compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url {
            picked = url
        }
    }
}

// MARK: - 订阅设置弹窗（编辑已有订阅源）

struct SubscriptionSettingsSheet: View {
    @EnvironmentObject private var store: RadioStore
    @Environment(\.dismiss) private var dismiss
    let sub: Subscription
    @State private var name: String
    @State private var epg: String
    @State private var confirmDelete = false

    init(sub: Subscription) {
        self.sub = sub
        _name = State(initialValue: sub.name)
        _epg = State(initialValue: sub.epgUrl)
    }

    private var stationCount: Int {
        store.stations.filter { $0.subId == sub.id }.count
    }

    /// 本地导入还是远程订阅。
    private var isLocalSource: Bool {
        URL(string: sub.url)?.isFileURL ?? false
    }

    /// 来源展示：远程显示订阅地址，本地导入显示文件名。
    private var sourceDisplay: String {
        guard let u = URL(string: sub.url) else { return sub.url }
        return u.isFileURL ? u.lastPathComponent : sub.url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("订阅名称", text: $name)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Text("电台")
                        Spacer()
                        Text("\(stationCount) 个").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text(isLocalSource ? "本地文件" : "订阅地址")
                        Spacer()
                        Text(sourceDisplay)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Section {
                    TextField("节目单地址（可选）", text: $epg)
                        .textFieldStyle(.roundedBorder)
                } header: {
                    Text("节目单")
                } footer: {
                    Text("可选，支持 XMLTV 或 JSON 节目单；若列表本身已自带可留空。")
                }
                Section {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Text("移除订阅").frame(maxWidth: .infinity).foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("订阅设置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.updateSub(sub, name: name, epgUrl: epg)
                        dismiss()
                    }
                }
            }
            .alert("移除订阅", isPresented: $confirmDelete) {
                Button("移除", role: .destructive) {
                    store.removeSub(sub)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("移除订阅「\(sub.name)」及其电台？")
            }
        }
        .frame(width: 460, height: 460)
    }
}
