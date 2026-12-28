import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 侧边栏导航

enum SidebarTab: String, CaseIterable, Identifiable {
    case discover, broadcast, library
    var id: String { rawValue }

    var title: String {
        switch self {
        case .discover: "发现"
        case .broadcast: "广播"
        case .library: "资料库"
        }
    }

    var icon: String {
        switch self {
        case .discover: "globe"
        case .broadcast: "dot.radiowaves.left.and.right"
        case .library: "books.vertical"
        }
    }
}

// MARK: - 根视图

struct RootView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager
    @State private var selected: SidebarTab? = .broadcast
    @State private var search = ""

    private var trimmedSearch: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var isSearching: Bool { !trimmedSearch.isEmpty }

    private var currentTab: SidebarTab { selected ?? .broadcast }

    private var visibleStations: [RadioStation] {
        if isSearching { return store.stations(matching: trimmedSearch) }
        switch currentTab {
        case .discover, .broadcast: return store.stations
        case .library: return store.filteredStations()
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
            case .discover: DiscoverTabView()
            case .broadcast: BroadcastTabView()
            case .library: RadioTabView()
            }
        }
    }
}

// MARK: - 侧边栏

struct SidebarView: View {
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
        0
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("", text: $search)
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
    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.6"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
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
    @EnvironmentObject private var player: PlayerManager
    let items: [RadioStation]

    var body: some View {
        ForEach(items) { station in
            StationRow(
                station: station,
                playing: player.current?.id == station.id,
                onTap: { player.play(station) })
            if station.id != items.last?.id {
                Divider().padding(.leading, 70)
            }
        }
    }
}

// MARK: - 发现页（复刻 COOL Radio 版式）

struct DiscoverTabView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager

    var body: some View {
        let sections = store.discoverSections()
        let live = sections.live
        let upcoming = sections.upcoming
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                PageTitle(title: "发现")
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
                HStack(spacing: 12) {
                    ForEach(store.latestStations(12)) { station in
                        StationGridCard(
                            station: station,
                            playing: player.current?.id == station.id,
                            onTap: { player.play(station) })
                            .frame(width: 128)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 176)
        }
    }

    private func liveSection(_ entries: [StationEPG]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "正在直播", showsChevron: true)
            HorizontalCarousel {
                HStack(spacing: 12) {
                    ForEach(entries) { e in
                        StationGridCard(
                            station: e.station,
                            playing: player.current?.id == e.station.id,
                            onTap: { player.play(e.station) },
                            epgTitle: e.cur?.title)
                            .frame(width: 128)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 176)
        }
    }

    private func upcomingSection(_ entries: [StationEPG]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "即将播出", showsChevron: true)
            HorizontalCarousel {
                HStack(spacing: 12) {
                    ForEach(entries) { e in
                        StationGridCard(
                            station: e.station,
                            playing: player.current?.id == e.station.id,
                            onTap: { player.play(e.station) },
                            epgTitle: e.next?.title)
                            .frame(width: 128)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 176)
        }
    }
}

// MARK: - 广播页（最近 / 经常收听）

struct BroadcastTabView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager

    var body: some View {
        let favorites = store.favoriteStations()
        let recent = store.recentStations()
        let frequent = store.frequentStations()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                PageTitle(title: "广播")
                if !favorites.isEmpty { favoriteSection(favorites) }
                if !frequent.isEmpty { frequentSection(frequent) }
                if !recent.isEmpty { recentSection(recent) }
                if favorites.isEmpty && recent.isEmpty && frequent.isEmpty { emptyState }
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

    /// 取当前/即将节目名作为卡片节目单副标题；无节目单时返回 nil。
    private func epgTitle(for station: RadioStation) -> String? {
        let (cur, next) = store.currentNext(for: station)
        return cur?.title ?? next?.title
    }

    private func favoriteSection(_ list: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "收藏", showsChevron: true)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { _, station in
                        StationGridCard(
                            station: station,
                            playing: player.current?.id == station.id,
                            onTap: { player.play(station) },
                            epgTitle: epgTitle(for: station))
                            .frame(width: 128)
                            .draggable(station.id)
                            .dropDestination(for: String.self) { ids, location in
                                guard let dragged = ids.first, dragged != station.id else { return false }
                                store.moveFavorite(draggedId: dragged, to: station.id, after: location.x > 64)
                                return true
                            }
                    }
                    // 末尾落点：拖拽到此追加到收藏末尾。
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: 12, height: 176)
                        .dropDestination(for: String.self) { ids, _ in
                            guard let dragged = ids.first else { return false }
                            store.moveFavorite(draggedId: dragged, to: nil, after: true)
                            return true
                        }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 176)
        }
    }

    private func recentSection(_ list: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "最近收听", showsChevron: true)
            HorizontalCarousel {
                HStack(spacing: 12) {
                    ForEach(list) { station in
                        StationGridCard(
                            station: station,
                            playing: player.current?.id == station.id,
                            onTap: { player.play(station) })
                            .frame(width: 128)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 176)
        }
    }

    private func frequentSection(_ list: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "经常收听", showsChevron: true)
            HorizontalCarousel {
                HStack(spacing: 12) {
                    ForEach(list) { station in
                        StationGridCard(
                            station: station,
                            playing: player.current?.id == station.id,
                            onTap: { player.play(station) },
                            epgTitle: epgTitle(for: station))
                            .frame(width: 128)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 176)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 44)).foregroundStyle(.secondary)
            Text("还没有收听记录").font(.title3).fontWeight(.semibold)
            Text("在发现或资料库中打开电台，这里会显示最近和经常收听的台。")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(60)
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

/// 主面板左上角的页面级大标题
struct PageTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 26, weight: .bold))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 资料库页（订阅电台分组浏览）

/// 资料库宫格画廊卡片：台标在上，名称/地区在下，无卡片底色块，左对齐（对标发现页横向卡片样式）。
struct StationGridCard: View {
    @EnvironmentObject private var store: RadioStore
    let station: RadioStation
    let playing: Bool
    let onTap: () -> Void
    /// 外部指定的当前/即将节目名；为空时回退到地区副标题。
    var epgTitle: String? = nil

    private var isFav: Bool { store.isFavorite(station) }

    private var subtitle: String {
        if let epgTitle, !epgTitle.trimmingCharacters(in: .whitespaces).isEmpty {
            return epgTitle
        }
        let region = station.tags.trimmingCharacters(in: .whitespaces)
        return region.isEmpty ? station.group : region
    }

    var body: some View {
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
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .contextMenu {
            Button {
                store.toggleFavorite(station)
            } label: {
                Label(isFav ? "取消收藏" : "添加收藏", systemImage: isFav ? "star.fill" : "star")
            }
        }
    }
}

/// 资料库分组画廊：按地区分组，每组标题 + 一行横向可滑动卡片。
struct StationGridView: View {
    let stations: [RadioStation]

    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager

    private var groups: [(name: String, items: [RadioStation])] {
        store.grouped(stations)
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(groups, id: \.name) { group in
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: group.name, showsChevron: true)
                        .padding(.horizontal, 16)
                    HorizontalCarousel {
                        HStack(spacing: 12) {
                            ForEach(group.items) { s in
                                StationGridCard(
                                    station: s,
                                    playing: player.current?.id == s.id,
                                    onTap: { player.play(s) })
                                    .frame(width: 128)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .frame(height: 176)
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

    var body: some View {
        let list = store.filteredStations()
        ScrollView {
            VStack(spacing: 12) {
                headerRow
                if store.stations.isEmpty {
                    emptyState
                } else if list.isEmpty {
                    Spacer()
                    Text("没有匹配的电台").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    StationGridView(stations: list)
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

    /// 进入资料库页默认选中首个订阅源；仅当当前选中的源已失效（首次进入或被删）时回落首项，不覆盖用户已选。
    private func selectFirstSubscription() {
        guard !store.subs.contains(where: { $0.id == store.activeFilter }) else { return }
        store.activeFilter = store.subs.first?.id ?? "all"
    }

    /// 各订阅源电台数量：store 内随列表缓存，标签内查表 O(1)。
    private var subCount: [String: Int] {
        store.stationCountBySub()
    }

    /// 标题行：左上角大标题居左，分段控件保持整行水平居中，二者同一水平线。
    private var headerRow: some View {
        ZStack(alignment: .leading) {
            PageTitle(title: "资料库")
            chips.frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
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
        .onChange(of: selected) { _, nv in
            store.activeFilter = nv
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 44)).foregroundStyle(.secondary)
            Text("还没有订阅电台").font(.title3).fontWeight(.semibold)
            Text("通过电台列表链接订阅，支持 M3U、PLS、XSPF、ASX 或 JSON，\n节目单可使用 XMLTV 或 JSON 格式。")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            // 占位：订阅入口在设置面板「订阅源」分组
            Text("在设置里添加订阅源或导入本地列表。").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(60)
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
    let onTap: () -> Void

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

    init(url: String, size: CGFloat = 46, showsBackground: Bool = true) {
        self.url = url
        self.size = size
        self.showsBackground = showsBackground
        // 首帧直接带上内存缓存命中的图，避免 onAppear 之前先闪一帧占位图标。
        let cached = LogoCache.shared.cachedImage(for: url)
        _image = State(initialValue: cached)
        _opaque = State(initialValue: cached.map { Self.isOpaque($0) } ?? false)
    }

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
                // 复用单元格切台：内存命中先填新台标，未命中再清旧图，避免旧图残留或闪帧。
                if let cached = LogoCache.shared.cachedImage(for: newURL) {
                    image = cached
                    opaque = Self.isOpaque(cached)
                } else {
                    image = nil
                }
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
