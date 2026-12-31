import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AVKit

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

    /// 搜索结果（匹配 + 分组），Store 内按版本与关键词缓存；非搜索页由各 Tab 自行取数。
    private var searchResult: (stations: [RadioStation], groups: StationGroups) {
        store.searchData(trimmedSearch)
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
            let result = searchResult
            StationListView(groups: result.groups)
                .navigationTitle("")
                .overlay {
                    if result.stations.isEmpty {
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
    @Binding var selection: SidebarTab?
    @Binding var search: String
    @FocusState private var searchFocused: Bool
    @AppStorage("sidebarOpacity") private var sidebarOpacity = 0.0

    /// 实底板颜色：直接取系统窗口底色；纯玻璃（0）时不叠，滑到 1 才盖满。
    private var sidebarSolidColor: Color {
        Color(nsColor: .windowBackgroundColor)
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
                // 完整 behindWindow 毛玻璃：不随实底程度衰减，保证能透出下层颜色
                SidebarMaterial()
                    .allowsHitTesting(false)
                // 实色板：按不透明度叠在玻璃之上，0 纯玻璃、1 盖满
                sidebarSolidColor
                    .opacity(sidebarOpacity)
                    .allowsHitTesting(false)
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

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索你喜欢的电台", text: $search)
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
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }
}

struct BrandHeader: View {
    @EnvironmentObject private var store: RadioStore

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return "\(short) (\(build))"
        }
        return short
    }

    var body: some View {
        HStack(spacing: 11) {
            Button {
                StatusBarController.shared?.showPanel()
            } label: {
                BrandIcon(size: 40)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("设置")
            VStack(alignment: .leading, spacing: 2) {
                // 与会计助手一致按两行排版，避免窄侧边栏把名称截断成“少年先生的…”。
                Text("少年先生的\n电台")
                    .font(.system(size: 19.5, weight: .semibold))
                    .lineLimit(2)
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
            // 名称两行时整体自然撑高；仅保留与 40pt 品牌图标对齐的最小高度。
            .frame(minHeight: 40)
            Spacer(minLength: 0)

            // 与「少年先生的会计助手」品牌区右侧操作按钮同一位置与规格：
            // 24×24 点击区、15pt medium 图标；刷新中替换为小菊花并禁用重复点击。
            Button {
                Task { await store.refreshAll() }
            } label: {
                Group {
                    if store.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(store.isBusy)
            .help(store.isBusy ? "正在刷新订阅与节目单…" : "刷新订阅与节目单")
            .animation(.easeInOut(duration: 0.15), value: store.isBusy)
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

    // 品牌图只从 bundle 读取解码一次并按深浅色缓存：侧边栏会因搜索输入、切页、
    // 播放状态变化频繁重建，不能在每次 body 计算时同步读盘解码同一张 PNG。
    // 统一裁掉素材四周透明边距，保证不同内边距的图标都铺满同一品牌框。
    private static let lightImage = loadBundleImage(named: "AppIconLight")?.trimmingTransparentBorder()
    private static let darkImage = loadBundleImage(named: "AppIconDark")?.trimmingTransparentBorder()

    private static func loadBundleImage(named name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }

    private static let fallbackTrimmed = NSApp.applicationIconImage?.trimmingTransparentBorder()

    private var image: NSImage? {
        (colorScheme == .dark ? Self.darkImage : Self.lightImage) ?? Self.fallbackTrimmed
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

private extension NSImage {
    /// 裁掉四周完全透明的边距，使不透明内容紧贴显示框；扫不到内容或无 alpha 时原样返回。
    func trimmingTransparentBorder() -> NSImage {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return self }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0,
              let provider = cg.dataProvider,
              let data = provider.data,
              let base = CFDataGetBytePtr(data) else { return self }
        let bpp = cg.bitsPerPixel / 8
        let stride = cg.bytesPerRow
        let hasAlpha = cg.bitsPerPixel > 24
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = base.advanced(by: y * stride)
            for x in 0..<w {
                let px = row.advanced(by: x * bpp)
                let alpha: UInt8 = hasAlpha ? px[bpp - 1] : 255
                if alpha > 8 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return self }
        // CGImage 坐标系原点在左下，需把顶部扫描结果换算回去
        let crop = CGRect(x: minX, y: h - maxY - 1, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cropped = cg.cropping(to: crop) else { return self }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }
}

// MARK: - 通用电台列表

struct StationListView: View {
    @EnvironmentObject private var player: PlayerManager
    let groups: StationGroups

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(groups, id: \.name) { group in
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
        let fresh = store.latestStations(12)
        PanelScaffold {
            PageTitle(title: "发现")
            if !fresh.isEmpty { freshSection(fresh) }
            if !live.isEmpty { liveSection(live) }
            if !upcoming.isEmpty { upcomingSection(upcoming) }
            if fresh.isEmpty && live.isEmpty && upcoming.isEmpty {
                PanelEmptyState(
                    icon: "dot.radiowaves.left.and.right",
                    title: "还没有可发现的电台",
                    message: "订阅并更新电台列表后，这里会展示新鲜上线、正在直播和即将播出的节目。"
                )
            }
        }
    }

    private func freshSection(_ list: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "新鲜上线", showsChevron: true)
            CardCarousel {
                ForEach(list) { station in
                    StationGridCard(
                        station: station,
                        playing: player.current?.id == station.id,
                        onTap: { player.play(station) })
                        .frame(width: 128)
                }
            }
        }
    }

    private func liveSection(_ entries: [StationEPG]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "正在直播", showsChevron: true)
            CardCarousel {
                ForEach(entries) { e in
                    StationGridCard(
                        station: e.station,
                        playing: player.current?.id == e.station.id,
                        onTap: { player.play(e.station) },
                        epgTitle: e.cur?.title)
                        .frame(width: 128)
                }
            }
        }
    }

    private func upcomingSection(_ entries: [StationEPG]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "即将播出", showsChevron: true)
            CardCarousel {
                ForEach(entries) { e in
                    StationGridCard(
                        station: e.station,
                        playing: player.current?.id == e.station.id,
                        onTap: { player.play(e.station) },
                        epgTitle: e.next?.title)
                        .frame(width: 128)
                }
            }
        }
    }
}

// MARK: - 广播页（最近 / 经常收听）

struct BroadcastTabView: View {
    @EnvironmentObject private var store: RadioStore
    @EnvironmentObject private var player: PlayerManager
    @State private var showManageFavorites = false

    var body: some View {
        let favorites = store.favoriteStations()
        let recent = store.recentStations()
        let frequent = store.frequentStations()
        PanelScaffold {
            PageTitle(title: "广播")
            if !favorites.isEmpty { favoriteSection(favorites) }
            if !frequent.isEmpty { frequentSection(frequent) }
            if !recent.isEmpty { recentSection(recent) }
            if favorites.isEmpty && recent.isEmpty && frequent.isEmpty {
                PanelEmptyState(
                    icon: "dot.radiowaves.left.and.right",
                    title: "还没有收听记录",
                    message: "在发现或资料库中打开电台，这里会显示最近和经常收听的台。"
                )
            }
        }
        .sheet(isPresented: $showManageFavorites) {
            FavoriteManageSheet()
                .environmentObject(store)
        }
    }

    /// 取当前/即将节目名作为卡片节目单副标题；无节目单时返回 nil。
    private func epgTitle(for station: RadioStation) -> String? {
        let (cur, next) = store.currentNext(for: station)
        return cur?.title ?? next?.title
    }

    private func favoriteSection(_ list: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // 占满整行后用 overlay 放右侧管理按钮：按钮不参与撑高标题行，
            // 收藏标题到卡片的间距与其他分组保持一致。
            SectionHeader(title: "收藏", showsChevron: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    Button {
                        showManageFavorites = true
                    } label: {
                        Label("管理", systemImage: "arrow.up.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("管理收藏排序")
                }
            CardCarousel {
                ForEach(list) { station in
                    StationGridCard(
                        station: station,
                        playing: player.current?.id == station.id,
                        onTap: { player.play(station) },
                        epgTitle: epgTitle(for: station))
                        .frame(width: 128)
                }
            }
        }
    }

    private func recentSection(_ list: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "最近收听", showsChevron: true)
            CardCarousel {
                ForEach(list) { station in
                    StationGridCard(
                        station: station,
                        playing: player.current?.id == station.id,
                        onTap: { player.play(station) })
                        .frame(width: 128)
                }
            }
        }
    }

    private func frequentSection(_ list: [RadioStation]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "经常收听", showsChevron: true)
            CardCarousel {
                ForEach(list) { station in
                    StationGridCard(
                        station: station,
                        playing: player.current?.id == station.id,
                        onTap: { player.play(station) },
                        epgTitle: epgTitle(for: station))
                        .frame(width: 128)
                }
            }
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

/// 主面板左上角的页面级大标题
struct PageTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 26, weight: .bold))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 发现 / 广播 / 资料库三个主面板共用的滚动骨架。
/// 统一水平边距、顶部 inset、标题到内容的节奏与底部播放栏留白，
/// 避免各页各维护一套 padding / contentMargins 后出现像素级漂移。
/// 内容区固定为 leading 对齐、30pt 分组间距的 LazyVStack。
struct PanelScaffold<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                content()
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 108)
        }
        .ignoresSafeArea(.container, edges: .top)
        .contentMargins(.top, 20, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .navigationTitle("")
    }
}

/// 三页统一的空状态：图标 + 标题 + 说明（可选补充行），在滚动可视区内居中。
struct PanelEmptyState: View {
    let icon: String
    let title: String
    let message: String
    var footnote: String? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.title3)
                .fontWeight(.semibold)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let footnote {
                Text(footnote)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 40)
        .containerRelativeFrame(.vertical)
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
            ShareLink(item: "\(station.name)\n\(station.url)") {
                Label("分享电台", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// 资料库分组画廊：按地区分组，每组标题 + 一行横向可滑动卡片。
struct StationGridView: View {
    /// 已按订阅源过滤并分组好的数据（Store 缓存），避免音量变化时重复分组。
    let groups: StationGroups

    @EnvironmentObject private var player: PlayerManager

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 30) {
            ForEach(groups, id: \.name) { group in
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeader(title: group.name, showsChevron: true)
                    CardCarousel {
                        ForEach(group.items) { s in
                            StationGridCard(
                                station: s,
                                playing: player.current?.id == s.id,
                                onTap: { player.play(s) })
                                .frame(width: 128)
                        }
                    }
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
        let data = store.libraryData()
        PanelScaffold {
            headerRow
            if store.stations.isEmpty {
                PanelEmptyState(
                    icon: "dot.radiowaves.left.and.right",
                    title: "还没有订阅电台",
                    message: "通过电台列表链接订阅，支持 M3U、PLS、XSPF、ASX 或 JSON，节目单可使用 XMLTV 或 JSON 格式。",
                    footnote: "在设置里添加订阅源或导入本地列表。"
                )
            } else if data.stations.isEmpty {
                PanelEmptyState(
                    icon: "dot.radiowaves.left.and.right",
                    title: "暂无可显示的电台",
                    message: "当前订阅源中没有可显示的电台，可在设置中刷新订阅列表。"
                )
            } else {
                StationGridView(groups: data.groups)
            }
        }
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

    /// 标题行：与发现/广播共用同一标题基线；订阅源胶囊以 overlay 整行居中，
    /// 不参与撑高标题行，避免切换 tab 时标题与首排卡片上下跳动。
    private var headerRow: some View {
        PageTitle(title: "资料库")
            .overlay(alignment: .center) { chips }
    }

    /// 订阅源切换：胶囊分段控件（选中段浮起紫胶囊 + 滑动过渡），整行居中排列。
    private var chips: some View {
        PillSegmentedControl(
            selection: $selected,
            items: store.subs.map { sub in
                (id: sub.id, title: "\(sub.name)  \(subCount[sub.id] ?? 0)")
            }
        )
        .onChange(of: selected) { _, nv in
            store.activeFilter = nv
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
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary)
                Slider(value: $player.volume, in: 0...1).frame(width: 90)
            }
            RoutePickerButton()
                .frame(width: 20, height: 20)
                .help("选择音频输出设备")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .modifier(GlassCapsule(clear: true))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// 系统 AirPlay / 音频输出路由选择按钮（蓝牙、HomePod、外接音箱等）。
struct RoutePickerButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        // 去掉按钮边框，与播放栏其他 plain 图标按钮一致；图标用系统模板色，自动适配深浅色。
        view.isRoutePickerButtonBordered = false
        return view
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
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

// MARK: - 收藏排序管理弹窗

/// 收藏排序管理：用上移/下移箭头调整顺序、移除收藏，替代横向卡片上困难的拖拽排序。
struct FavoriteManageSheet: View {
    @EnvironmentObject private var store: RadioStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.favorites.isEmpty {
                    ContentUnavailableView {
                        Label("还没有收藏", systemImage: "star")
                    } description: {
                        Text("在电台卡片上右键选择「添加收藏」，收藏会按顺序显示在广播页。")
                    }
                } else {
                    List {
                        ForEach(store.favorites, id: \.self) { favoriteId in
                            FavoriteOrderRow(favoriteId: favoriteId)
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .navigationTitle("管理收藏")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { exportFavorites() } label: {
                        Label("导出收藏", systemImage: "square.and.arrow.up")
                    }
                    .disabled(store.favorites.isEmpty)
                    .help("导出为 M3U 播放列表")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(width: 480, height: 520)
    }

    /// 把当前收藏按顺序导出为 M3U 文件（含台标/分组属性），供其他播放器或备份使用。
    private func exportFavorites() {
        let text = M3UPlaylist.build(from: store.favoriteStations())
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "m3u") ?? .audio]
        panel.nameFieldStringValue = "少年先生的电台-收藏.m3u"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                AppLog.refresh.info("收藏已导出：\(url.lastPathComponent, privacy: .public)")
            } catch {
                AppLog.refresh.error("导出收藏失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// 生成兼容常见播放器的 M3U 文本。
enum M3UPlaylist {
    static func build(from stations: [RadioStation]) -> String {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "\"", with: "'")
             .replacingOccurrences(of: "\n", with: " ")
             .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var lines = ["#EXTM3U"]
        for s in stations {
            var attrs = ""
            let tvgId = escape(s.tvgId)
            let logo = escape(s.logo)
            let group = escape(s.group)
            if !tvgId.isEmpty { attrs += " tvg-id=\"\(tvgId)\"" }
            if !logo.isEmpty { attrs += " tvg-logo=\"\(logo)\"" }
            if !group.isEmpty { attrs += " group-title=\"\(group)\"" }
            lines.append("#EXTINF:-1\(attrs),\(escape(s.name))")
            lines.append(s.url)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// 收藏管理列表中的一行：台标、名称/来源，右侧上移、下移、移除。
private struct FavoriteOrderRow: View {
    @EnvironmentObject private var store: RadioStore
    let favoriteId: String

    private var station: RadioStation? {
        store.stations.first { $0.id == favoriteId }
    }

    private var subtitle: String {
        guard let s = station else { return "该电台已不在当前订阅列表，可移除这条记录" }
        let parts = [s.group, s.tags]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    private var isFirst: Bool { store.favorites.first == favoriteId }
    private var isLast: Bool { store.favorites.last == favoriteId }

    var body: some View {
        HStack(spacing: 12) {
            LogoView(url: station?.logo ?? "", size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(station?.name ?? "已失效的电台")
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(station == nil ? .secondary : .primary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                actionButton("chevron.up", help: "上移", disabled: isFirst) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.moveFavorite(id: favoriteId, up: true)
                    }
                }
                actionButton("chevron.down", help: "下移", disabled: isLast) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.moveFavorite(id: favoriteId, up: false)
                    }
                }
                actionButton("xmark", help: "移除收藏", destructive: true) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        store.removeFavorite(id: favoriteId)
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func actionButton(_ symbol: String, help: String, destructive: Bool = false,
                              disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(destructive ? Color.red.opacity(0.85) : Color.secondary)
        .opacity(disabled ? 0.3 : 1)
        .disabled(disabled)
        .help(help)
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

    /// 以独立窗口承载时，由窗口控制器注入用于关闭窗口；sheet 语境下为 nil。
    private let onFinished: (() -> Void)?

    init(onFinished: (() -> Void)? = nil) {
        self.onFinished = onFinished
    }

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
                    Button("取消") { finish() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        adding = true
                        Task {
                            await store.addSubscription(url: url, name: name, epgUrl: epg)
                            adding = false
                            finish()
                        }
                    }
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || adding)
                }
            }
        }
        .frame(width: 520, height: 430)
    }

    private func finish() {
        dismiss()
        onFinished?()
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

    /// 以独立窗口承载时用于关闭窗口；sheet 语境下为 nil。
    private let onFinished: (() -> Void)?

    init(onFinished: (() -> Void)? = nil) {
        self.onFinished = onFinished
    }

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
                    Button("取消") { finish() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        importing = true
                        Task {
                            if let picked {
                                await store.addLocalSubscription(fileURL: picked, name: name, epgUrl: epg)
                            }
                            importing = false
                            finish()
                        }
                    }
                    .disabled(picked == nil || importing)
                }
            }
        }
        .frame(width: 520, height: 430)
    }

    private func finish() {
        dismiss()
        onFinished?()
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
    @State private var url: String
    @State private var epg: String
    @State private var confirmDelete = false
    @State private var invalidURL = false

    /// 以独立窗口承载时用于关闭窗口；sheet 语境下为 nil。
    private let onFinished: (() -> Void)?

    init(sub: Subscription, onFinished: (() -> Void)? = nil) {
        self.sub = sub
        self.onFinished = onFinished
        _name = State(initialValue: sub.name)
        _url = State(initialValue: sub.url)
        _epg = State(initialValue: sub.epgUrl)
    }

    private var stationCount: Int {
        // 命中随 stationsVersion 失效的订阅计数缓存，避免表单每次输入都全量遍历电台。
        store.stationCountBySub()[sub.id] ?? 0
    }

    /// 本地导入还是远程订阅。
    private var isLocalSource: Bool {
        URL(string: sub.url)?.isFileURL ?? false
    }

    /// 本地来源展示文件名。
    private var localFileName: String {
        guard let u = URL(string: sub.url), u.isFileURL else { return sub.url }
        return u.lastPathComponent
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
                    if isLocalSource {
                        HStack {
                            Text("本地文件")
                            Spacer()
                            Text(localFileName)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } else {
                        TextField("订阅地址", text: $url)
                            .textFieldStyle(.roundedBorder)
                            .disableAutocorrection(true)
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
                    HStack(spacing: 0) {
                        Button {
                            saveChanges()
                        } label: {
                            Text("保存")
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)

                        Divider()

                        Button {
                            finish()
                        } label: {
                            Text("取消")
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                    }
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
            .alert("移除订阅", isPresented: $confirmDelete) {
                Button("移除", role: .destructive) {
                    store.removeSub(sub)
                    finish()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("移除订阅「\(sub.name)」及其电台？")
            }
            .alert("订阅地址无效", isPresented: $invalidURL) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请输入有效的 http 或 https 订阅链接。")
            }
        }
        .frame(width: 460, height: 480)
    }

    private func saveChanges() {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isLocalSource {
            guard let u = URL(string: trimmedURL),
                  let scheme = u.scheme?.lowercased(),
                  ["http", "https"].contains(scheme) else {
                invalidURL = true
                return
            }
        }
        store.updateSub(sub, name: name,
                        url: isLocalSource ? nil : trimmedURL,
                        epgUrl: epg)
        finish()
    }

    private func finish() {
        dismiss()
        onFinished?()
    }
}
