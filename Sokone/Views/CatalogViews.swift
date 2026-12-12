//
//  商品と店舗の一覧・編集
//  同名の候補を容量と住所で見分けられるようにする
//

import Combine
import CoreLocation
import OSLog
import SafariServices
import StoreKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

extension Store {
    // 店舗の選択やグラフの絞り込みで同じ固定候補を使う
    static var unknownChoice: CatalogChoice {
        CatalogChoice(id: unknownID, name: unknownName, detail: "", archived: false)
    }

    // 店舗の候補を集計し、画面で使う順序に並べてから渡す
    static func choicesByReferenceCount(_ stores: [Store], records: [PriceRecord], prioritizeProductCount: Bool = false) -> [CatalogChoice] {
        var counts: [UUID: Int] = [:]
        var productIDsByStore: [UUID: Set<UUID>] = [:]
        for record in records {
            counts[record.storeID, default: 0] += 1
            // 店舗編集で表示する商品数は、同じ商品IDを店舗ごとに1件と数える
            productIDsByStore[record.storeID, default: []].insert(record.productID)
        }
        return stores.sorted { left, right in
            if prioritizeProductCount {
                let leftProducts = productIDsByStore[left.id]?.count ?? 0
                let rightProducts = productIDsByStore[right.id]?.count ?? 0
                if leftProducts != rightProducts { return rightProducts < leftProducts }
            }
            let leftCount = counts[left.id, default: 0]
            let rightCount = counts[right.id, default: 0]
            if leftCount != rightCount { return rightCount < leftCount }
            let nameOrder = left.name.localizedStandardCompare(right.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            let addressOrder = left.address.localizedStandardCompare(right.address)
            if addressOrder != .orderedSame { return addressOrder == .orderedAscending }
            return left.id.uuidString < right.id.uuidString
        }.map { store in
            CatalogChoice(id: store.id, name: store.name, detail: store.address, archived: store.archived,
                          productCount: productIDsByStore[store.id]?.count ?? 0)
        }
    }
}

extension ModelContext {
    // タグ候補は画面を開いたときや編集後に作り直す
    func fetchCatalogTags(including draftNames: [String]) throws -> [CatalogTag] {
        let products = try fetch(FetchDescriptor<Product>(sortBy: [SortDescriptor(\Product.name)]))
        let masters = try fetch(FetchDescriptor<ProductTag>(sortBy: [SortDescriptor(\ProductTag.name)]))
        return catalogTags(products, including: masters.map(\.name) + draftNames)
    }

    /// 新しい商品・店舗を保存する。失敗したら取り消して false
    func saveNew(_ item: some PersistentModel, changes: CatalogChanges) -> Bool {
        insert(item)
        do {
            try saveCatalogChanges(changes)
            return true
        } catch {
            rollback()
            return false
        }
    }
}

struct CatalogTag: Identifiable {
    let id: String
    let name: String
    var productCount = 0
}

// タグの表記ゆれをまとめ、アーカイブを含む商品ごとに1件と数える
func catalogTags(_ products: [Product], including extraNames: [String] = []) -> [CatalogTag] {
    var tags: [String: CatalogTag] = [:]
    for name in extraNames {
        let key = searchKey(name)
        if !key.isEmpty && tags[key] == nil { tags[key] = CatalogTag(id: key, name: name) }
    }
    for product in products {
        var counted: Set<String> = []
        for name in product.tags {
            let key = searchKey(name)
            guard !key.isEmpty, counted.insert(key).inserted else { continue }
            tags[key, default: CatalogTag(id: key, name: name)].productCount += 1
        }
    }
    return tags.values.sorted { left, right in
        if left.productCount != right.productCount { return right.productCount < left.productCount }
        let nameOrder = left.name.localizedStandardCompare(right.name)
        return nameOrder == .orderedSame ? left.id < right.id : nameOrder == .orderedAscending
    }
}

private enum TagFilter: Equatable {
    case all, untagged, tag(String)
}

private struct CatalogTagPanel: View {
    private struct ViewportHeight: ViewModifier, Animatable {
        var height: CGFloat

        // 一覧の行レイアウトにもアニメーション途中の高さを渡す
        var animatableData: CGFloat {
            get { height }
            set { height = newValue }
        }

        func body(content: Content) -> some View {
            content.frame(height: height)
        }
    }

    private struct ResizeHandleShape: Shape {
        var bend: CGFloat

        // 一覧の高さと同じアニメーションで、平らな形を経由して向きを変える
        var animatableData: CGFloat {
            get { bend }
            set { bend = newValue }
        }

        func path(in rect: CGRect) -> Path {
            let offset = rect.height * bend / 2
            return Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY - offset))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.midY + offset))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY - offset))
            }
        }
    }

    let tags: [String]
    let selection: TagFilter
    let onSelect: (TagFilter) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("catalogTagPanelRows") private var preferredRows = 3
    @AppStorage("catalogTagPanelCollapsedRows") private var collapsedRows = 3
    @State private var displayedRows: Int?
    @State private var rowHeight = CompactCatalogSpacing.minimumHeight
    @State private var contentHeight: CGFloat = 0
    @GestureState private var dragOffset: CGFloat = 0
    private let rowSpacing = CompactCatalogSpacing.vertical

    private var rowPitch: CGFloat { rowHeight + rowSpacing }
    private var maximumHeight: CGFloat { max(rowHeight, contentHeight) }
    private var maximumRows: Int { rowCount(at: maximumHeight) }

    private var restingHeight: CGFloat {
        let requested = CGFloat(max(1, displayedRows ?? preferredRows)) * rowPitch - rowSpacing
        // 最初のレイアウト後、タグが少ない場合は実際の行数まで縮める
        return 0 < contentHeight ? boundedHeight(requested) : requested
    }

    private var visibleHeight: CGFloat {
        dragOffset == 0 ? restingHeight : boundedHeight(restingHeight + dragOffset)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical) {
                // 折り返しでも「すべて」が先頭、「タグなし」が末尾になる順で並べる
                AZFlowLayout(spacing: CompactCatalogSpacing.horizontal, rowSpacing: rowSpacing, alignment: .leading) {
                    chip("すべて", filter: .all, muted: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = max(1, $0) }
                    ForEach(tags, id: \.self) { tag in
                        chip(tag, filter: .tag(searchKey(tag)))
                    }
                    chip("タグなし", filter: .untagged, muted: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .modifier(ViewportHeight(height: visibleHeight))
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)

            if 1 < maximumRows { resizeHandle }
            if tags.isEmpty {
                Text("商品編集でタグを追加できます").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: displayedRows) { _, rows in
            // 画面の状態を先に変更し、行数の保存は表示のアニメーションと分ける
            if let rows { preferredRows = rows }
        }
    }

    private var resizeHandle: some View {
        // 全行が収まれば上向き、隠れた行があれば下向きにしてドラッグ方向を示す
        let showsAllRows = maximumHeight <= visibleHeight + 0.5
        return ResizeHandleShape(bend: showsAllRows ? -1 : 1)
            .stroke(Color(uiColor: .tertiaryLabel), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            .frame(width: 40, height: 4)
            // 横幅いっぱいのドラッグ領域を使いながら、上下の余白を少し詰める
            .frame(maxWidth: .infinity, minHeight: 22)
            .contentShape(Rectangle())
            // ドラッグとタップを分け、ドラッグでは画面上の指の移動量を使う
            .highPriorityGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating($dragOffset) { value, offset, _ in offset = value.translation.height }
                .onEnded { value in
                    // 指を離したら最も近い行数に揃え、次回もその高さで開く
                    setVisibleRows(rowCount(at: boundedHeight(restingHeight + value.translation.height)))
                }
                .exclusively(before: TapGesture().onEnded { toggleExpanded() }))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("タグパネルの高さ")
            .accessibilityValue(Text("\(rowCount(at: restingHeight))行"))
            .accessibilityAction { toggleExpanded() }
            .accessibilityAdjustableAction { direction in
                let current = rowCount(at: restingHeight)
                switch direction {
                case .increment: setVisibleRows(min(current + 1, maximumRows))
                case .decrement: setVisibleRows(max(1, current - 1))
                @unknown default: break
                }
            }
    }

    private func toggleExpanded() {
        guard 1 < maximumRows else { return }
        // タップで切り替えるときだけ高さをアニメーションさせる
        let showsAllRows = maximumHeight <= restingHeight + 0.5
        let targetRows = showsAllRows ? min(collapsedRows, maximumRows - 1) : maximumRows
        setVisibleRows(targetRows, animation: reduceMotion ? nil : .easeInOut(duration: 0.35))
    }

    private func setVisibleRows(_ rows: Int, animation: Animation? = nil) {
        let current = rowCount(at: restingHeight)
        // タップでもドラッグでも、全行表示にする直前の行数を覚えておく
        if rows < maximumRows {
            collapsedRows = rows
        } else if current < maximumRows {
            collapsedRows = current
        }
        withAnimation(animation) { displayedRows = rows }
    }

    private func boundedHeight(_ height: CGFloat) -> CGFloat {
        min(max(rowHeight, height), maximumHeight)
    }

    private func rowCount(at height: CGFloat) -> Int {
        max(1, Int(((height + rowSpacing) / rowPitch).rounded()))
    }

    private func chip(_ title: String, filter: TagFilter, muted: Bool = false) -> some View {
        // 主画面では左右の内側余白を詰め、同じ行に収まりやすくする
        CatalogCapsule(title: title, selected: selection == filter, muted: muted,
                       minHeight: CompactCatalogSpacing.minimumHeight, style: .lemon, horizontalInset: 10) { onSelect(filter) }
    }
}

struct CatalogHome: View {
    @Environment(RecordPlanStore.self) private var recordPlans
    private enum SortOrder: String, CaseIterable {
        // 指定順とよく買うの設定を引き継ぎ、廃止した価格順は指定順に戻す
        case manual = "よく見る"
        case purchases = "よく買う"
        case recordDay = "記録日"

        var title: LocalizedStringKey {
            switch self {
            case .manual: "指定順"
            case .purchases: "よく買う"
            case .recordDay: "記録日"
            }
        }
    }

    private enum Page: Hashable {
        case editProduct(UUID, fromPriceHistory: Bool)
        case recordPurchase(UUID)
        case priceHistory(UUID)
    }

    private struct ProductHistory {
        var purchases = 0
        var latestDay: Int?
        var latestPurchase: PriceRecord?
    }

    private struct ProductRow: Identifiable {
        let id: UUID
        let purchases: Int
        let latestDay: Int?
        let price: Decimal?
    }

    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Product.name) private var products: [Product]
    @Query(sort: \Store.name) private var stores: [Store]
    @Query private var records: [PriceRecord]
    @AppStorage("catalogSortOrder") private var sortOrder: SortOrder = .manual
    @AppStorage("catalogSortAscending") private var sortAscending = false
    @AppStorage(RecordRetention.reviewedKey) private var retentionReviewed = false
    @AppStorage(RecordRetention.lastCheckedDayKey) private var retentionCheckedDay = 0
    @AppStorage(RecordRetention.lastNoticeDayKey) private var retentionNoticeDay = 0
    @State private var catalogRows: [ProductRow] = []
    @State private var availableTags: [String] = []
    // 新規商品の先頭表示は一覧の状態として管理し、指定順の番号には書き込まない
    @State private var newlyAddedProductIDs: [UUID] = []
    @State private var productEditMode: EditMode = .inactive
    @State private var reorderError = false
    @FocusState private var searchFocused: Bool
    @State private var path = NavigationPath()
    @State private var showingSettings = false
    @State private var search = ""
    @State private var tagFilter: TagFilter = .all
    @State private var editorRequest: CatalogEditRequest?
    @State private var showingTagManagement = false
    @State private var showingTagHelp = false
    @State private var showingProductHelp = false
    @State private var showingProductLimit = false
    @State private var retentionNoticeCount: Int?

    private var activeProducts: [Product] { products.filter { !$0.archived } }

    private var canCheckRetention: Bool {
        scenePhase == .active && path.isEmpty && !showingSettings && !searchFocused && !productEditMode.isEditing
            && editorRequest == nil && !showingTagManagement && !showingTagHelp && !showingProductHelp
            && !showingProductLimit && recordPlans.offer == nil && retentionNoticeCount == nil
    }

    // 一覧の入力やボタンの高さは保ち、標準行の上下余白だけを詰める
    private let compactRowInsets = EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)

    var body: some View {
        @Bindable var plans = recordPlans
        return VStack(spacing: 0) {
            // 広告付きプランの主画面だけでバナーを読み込む
            if plans.showsAds && path.isEmpty {
                HomeAdBanner()
            }

            NavigationStack(path: $path) {
                productList
                .navigationDestination(for: UUID.self) { id in
                    if let product = products.first(where: { $0.id == id }) {
                        ProductDetail(product: product, path: $path)
                    }
                }
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .editProduct(let id, let fromPriceHistory):
                        if let product = products.first(where: { $0.id == id }) {
                            ProductEditor(product: product, isPushed: true, onDelete: {
                                // 推移から編集を開いて削除したら、残っている推移画面も閉じる
                                path.removeLast(min(path.count, fromPriceHistory ? 2 : 1))
                            })
                        }
                    case .recordPurchase(let id):
                        if let product = activeProducts.first(where: { $0.id == id }) {
                            purchaseEditor(for: product)
                        }
                    case .priceHistory(let id):
                        if let product = products.first(where: { $0.id == id }) {
                            PurchasePriceHistory(product: product,
                                                 onEditProduct: { path.append(Page.editProduct(id, fromPriceHistory: true)) },
                                                 onAddRecord: { path.append(Page.recordPurchase(id)) })
                        }
                    }
                }
                // 他の画面と同じ書式のタイトルにする
                .navigationTitle("底値メモ")
                .navigationBarTitleDisplayMode(.inline)
                // 遷移先と同じくナビゲーションバーを表示し、遷移後に画面が下がらないようにする
                .toolbar(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("設定", systemImage: "gearshape") { showingSettings = true }
                            .labelStyle(.iconOnly)
                    }
                }
                .sheet(isPresented: $showingSettings) {
                    SettingsView().opaqueSheetBackground()
                }
            }
            .clipped()
        }
        .sheet(item: $plans.offer) { offer in
            RecordLimitSheet(offer: offer)
        }
        .alert("価格記録の保存期間", isPresented: Binding(
            get: { retentionNoticeCount != nil },
            set: { if !$0 { retentionNoticeCount = nil } }
        ), presenting: retentionNoticeCount) { _ in
            Button("設定で確認") { showingSettings = true }
            Button("あとで", role: .cancel) {}
        } message: { count in
            Text("価格記録の保存期間は全プラン共通で過去3年間です。期間外の記録が\(count)件あります。設定からバックアップを書き出し、整理する前に確認できます。")
        }
        .task(id: canCheckRetention) {
            guard canCheckRetention else { return }
            // 起動や画面復帰を優先し、主画面に落ち着いてから期限を確認する
            try? await Task.sleep(for: .seconds(8))
            while !Task.isCancelled {
                checkRecordRetention()
                // 長時間開いたままでも日付が変われば、その日の整理を行う
                try? await Task.sleep(for: .seconds(900))
            }
        }
        .background(SokonePalette.canvas)
        .onAppear { refreshCatalog(.all) }
        .onReceive(NotificationCenter.default.publisher(for: CatalogChanges.didSave, object: context).receive(on: RunLoop.main)) { notification in
            refreshCatalog(CatalogChanges.inNotification(notification))
        }
    }

    private func checkRecordRetention() {
        let now = Date.now
        let today = RecordDay.key(now)
        guard canCheckRetention, !context.hasChanges, retentionCheckedDay != today,
              retentionReviewed || retentionNoticeDay != today else { return }
        let cutoff = RecordRetention.cutoff(on: now)
        do {
            if retentionReviewed {
                _ = try context.pruneExpiredRecords(before: cutoff)
            } else {
                let expiredCount = try context.expiredRecordCount(before: cutoff)
                if 0 < expiredCount {
                    // 以前からある記録は、書き出しの機会と確認を設けてから削除する
                    retentionNoticeDay = today
                    retentionNoticeCount = expiredCount
                    return
                }
                retentionReviewed = true
            }
            retentionCheckedDay = today
        } catch {
            // 保存に失敗した日は確認済みにせず、次の機会に再試行する
            Logger(subsystem: "com.azukid.sokone", category: "PriceRecords")
                .error("期限切れの価格記録を整理できませんでした: \(error.localizedDescription, privacy: .private)")
        }
    }

    private var productList: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        let tags = availableTags
        // 商品名・メモの検索とタグの絞り込みを、通常の商品とアーカイブの両方に適用する
        let query = CatalogSearchQuery(search)
        let matching = products.filter { matches($0, query: query) }
        let activeByID = Dictionary(uniqueKeysWithValues: matching.filter { !$0.archived }.map { ($0.id, $0) })
        let rows = catalogRows.filter { activeByID[$0.id] != nil }
        let archived = matching.filter(\.archived)
        return List {
            Section {
                CatalogTagPanel(tags: tags, selection: tagFilter) { filter in
                    tagFilter = tagFilter == filter ? .all : filter
                    searchFocused = false
                }
                .listRowInsets(compactRowInsets)
                .listRowBackground(colors.tagBackground)
            } header: {
                HStack(spacing: 7) {
                    panelHeading("タグ")
                    panelHelpButton("タグのヘルプ") {
                        searchFocused = false
                        showingTagHelp = true
                    }
                    Spacer()
                    TagEditButton {
                        searchFocused = false
                        showingTagManagement = true
                    }
                }
                // タグ見出しと、ナビゲーションバー・パネルとの間を詰める
                .padding(.top, -16)
                .padding(.bottom, -4)
            }
            Section {
                // 検索欄と商品行を同じセクションに入れ、ひとつのパネルにする
                productControls(showsPriceHeader: !rows.isEmpty && !productEditMode.isEditing)
                if reorderError { Text("商品順を保存できませんでした").foregroundStyle(.red) }
                if matching.isEmpty {
                    Text(products.isEmpty ? "商品がありません" : "条件に一致する商品がありません")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    if let product = activeByID[row.id] {
                        productButton(product, price: row.price, isReordering: productEditMode.isEditing)
                            .listRowInsets(compactRowInsets)
                    }
                }
                .onMove(perform: sortOrder == .manual ? { moveProducts($0, to: $1, in: rows.compactMap { activeByID[$0.id] }) } : nil)
            } header: {
                HStack(spacing: 7) {
                    panelHeading("商品")
                    panelHelpButton("商品登録のヘルプ") {
                        searchFocused = false
                        showingProductHelp = true
                    }
                    Spacer()
                    if sortOrder == .manual && (1 < rows.count || productEditMode.isEditing) {
                        Button(productEditMode.isEditing ? "完了" : "並べ替え", action: toggleProductEditMode)
                            .font(.footnote)
                            .buttonStyle(.borderless)
                    }
                }
                // 商品見出しの上下をタグ見出しと同じ量だけ詰める
                .padding(.vertical, -4)
            }
            if !archived.isEmpty {
                Section {
                    ForEach(archived) { product in
                        productButton(product, price: nil)
                            .listRowInsets(compactRowInsets)
                    }
                } header: {
                    panelHeading("アーカイブ（非表示）")
                }
            }
        }
        .listStyle(.insetGrouped)
        .sokoneListBackground()
        .listSectionSpacing(8)
        // タグパネルの上に既定の上余白を設けず、ナビゲーションバーの直下から始める
        .contentMargins(.top, 0, for: .scrollContent)
        // 見出しの既定の最小の高さをなくし、見出しを引き上げた分だけパネルも上がるようにする
        .environment(\.defaultMinListHeaderHeight, 0)
        .environment(\.editMode, $productEditMode)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: tags.map(searchKey)) { _, keys in
            if case .tag(let key) = tagFilter, !keys.contains(key) { tagFilter = .all }
        }
        .alert("商品登録の上限", isPresented: $showingProductLimit) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\(Product.registrationLimitMessage)\n表示中の商品をアーカイブすると、新しい商品を追加できます。")
        }
        .sheet(isPresented: $showingTagManagement) {
            TagManagementSheet(draftNames: .constant([]), onEdit: updateTagFilter)
        }
        .sheet(isPresented: $showingTagHelp) {
            HelpTextSheet(text: """
                **タグで商品を分類する**
                一つの商品に複数のタグを付けられます。たとえば冷凍餃子に「冷凍」と「お気に入り」を付けると、どちらのタグからでも商品を探せます。

                商品をタップし、「価格の推移」の商品欄にある「編集」を開きます。「タグ」欄で付けたいタグを選んで保存します。選んだタグをもう一度タップすると外せます。候補にないタグは、名前を入力して「＋」で追加できます。

                **商品一覧を絞り込む**
                一覧の上でタグをタップすると、そのタグが付いた商品だけを表示します。「すべて」で絞り込みを解除し、「タグなし」でタグが一つも付いていない商品を表示します。タグパネル下のハンドルを上下に動かすと、表示する行数を調整できます。

                **タグを管理する**
                「タグ」見出しの右にある「編集」から、タグの名前の変更・削除ができます。タグを削除すると、商品からもそのタグが外れます。
                """)
        }
        .sheet(isPresented: $showingProductHelp) {
            HelpTextSheet(text: """
                **商品の登録方法**
                「探して無ければ追加」に商品名を入力します。一覧に同じ商品があれば、その商品を使います。見つからなければ、16文字以内の商品名を入力して右の「＋」をタップします。

                登録後に開く商品編集画面で、必要に応じてメモやタグを追加できます。

                **登録した商品を開く**
                商品の行をタップすると「価格の推移」が開きます。価格を追加するには「今日の価格を記録する」、商品名やタグなどを変更するには商品欄の「編集」をタップします。

                **価格の比較方法**
                内容量の増減を考慮して「100gあたり」などで比較する方法も検討しました。買い物のたびに内容量を確認して入力する手間がかかるため、商品1パッケージ分の税込価格で比較します。

                内容量が増減しても、同じ商品として価格を記録できます。内容量の違いを残したいときは、価格記録のメモに書いておけます。
                """)
        }
        .sheet(item: $editorRequest) { request in
            // シートから追加した場合も、保存に成功してから先頭表示する
            ProductEditor(product: products.first { $0.id == request.choice?.id }, name: request.name,
                          initialTags: request.choice == nil ? tagsForNewProduct : [], onSave: { product in
                if request.choice == nil {
                    showNewProductFirst(product)
                }
            })
            .opaqueSheetBackground()
        }
    }

    private func productControls(showsPriceHeader: Bool) -> some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        let controlInset: CGFloat = 6
        let backgroundVerticalInset: CGFloat = 2
        var rowInsets = compactRowInsets
        // 白い外枠と空色の背景の間隔を上と左右でそろえる
        rowInsets.top = rowInsets.leading - controlInset + backgroundVerticalInset
        return VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                CatalogSearchBar(text: $search, focused: $searchFocused,
                                 searchLabel: "商品を探して無ければ追加", addLabel: "商品を追加",
                                 canAdd: newProductName != nil, onAdd: addProduct)
                sortControls
            }
            // 空色の背景から検索欄までの上余白を左右とそろえる
            .padding(.top, controlInset - backgroundVerticalInset)
            .background {
                // 白い外枠に合わせて上側の角を丸め、下側は控えめにする
                UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 12,
                                       bottomTrailingRadius: 12, topTrailingRadius: 16)
                    .fill(colors.skyBackground)
                    .padding(.horizontal, -controlInset)
                    .padding(.vertical, -backgroundVerticalInset)
            }
            if showsPriceHeader {
                Text("直近の買い値")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .listRowInsets(rowInsets)
    }

    private func updateTagFilter(_ edit: ProductTagEdit) {
        // 絞り込み中のタグを改名したら、新しい名前で絞り込みを引き継ぐ
        guard case .tag(let key) = tagFilter else { return }
        switch edit {
        case .rename(let from, let to) where searchKey(from) == key: tagFilter = .tag(searchKey(to))
        case .remove(let name) where searchKey(name) == key: tagFilter = .all
        default: break
        }
    }

    private var sortControls: some View {
        SortControls(options: SortOrder.allCases, selection: sortOrder,
                     ascending: sortOrder == .manual ? nil : sortAscending, title: { $0.title }) { option in
            // 指定順の移動は見出しのボタンで開始し、自動順だけ再タップで昇順と降順を切り替える
            let selected = sortOrder == option
            guard !selected || option != .manual else { return }
            newlyAddedProductIDs.removeAll()
            if selected {
                sortAscending.toggle()
            } else {
                productEditMode = .inactive
                sortOrder = option
                sortAscending = false
            }
            catalogRows = sortedRows(catalogRows, products: products)
        }
    }

    private func matches(_ product: Product, query: CatalogSearchQuery) -> Bool {
        let tags = product.tags.map(searchKey)
        switch tagFilter {
        case .all: break
        case .untagged: guard tags.isEmpty else { return false }
        case .tag(let tag): guard tags.contains(tag) else { return false }
        }
        return query.matches(product.name) || query.matches(product.memo ?? "")
    }

    private func refreshCatalog(_ changes: CatalogChanges) {
        // タグだけの保存では価格記録を読み直さず、店舗だけの保存では一覧を更新しない
        guard !changes.intersection([.products, .tags, .records]).isEmpty,
              let products = try? context.fetch(FetchDescriptor<Product>(sortBy: [SortDescriptor(\Product.name)])) else { return }
        if !changes.intersection([.products, .tags]).isEmpty,
           let tags = try? context.fetch(FetchDescriptor<ProductTag>(sortBy: [SortDescriptor(\ProductTag.name)])) {
            availableTags = catalogTags(products, including: tags.map(\.name)).map(\.name)
        }
        if !changes.intersection([.products, .records]).isEmpty,
           let records = try? context.fetch(FetchDescriptor<PriceRecord>()) {
            let activeProducts = products.filter { !$0.archived }
            catalogRows = sortedRows(summarizedRows(for: activeProducts, records: records), products: activeProducts)
        }
    }

    private func summarizedRows(for products: [Product], records: [PriceRecord]) -> [ProductRow] {
        // 履歴は商品ごとに集計し、買い値には購入済みの直近記録の税込単価を使う
        let ids = Set(products.map(\.id))
        var history: [UUID: ProductHistory] = [:]
        for record in records where ids.contains(record.productID) {
            var summary = history[record.productID] ?? ProductHistory()
            if record.wasPurchased == true { summary.purchases += 1 }
            // 記録日の並べ替えには購入の有無や単価にかかわらず、記録に指定された日付を使う
            summary.latestDay = max(summary.latestDay ?? record.day, record.day)
            if record.hasComparablePurchase {
                if let latest = summary.latestPurchase {
                    if (latest.day, latest.createdAt) < (record.day, record.createdAt) { summary.latestPurchase = record }
                } else {
                    summary.latestPurchase = record
                }
            }
            history[record.productID] = summary
        }
        return products.map { product in
            let summary = history[product.id]
            return ProductRow(id: product.id, purchases: summary?.purchases ?? 0,
                              latestDay: summary?.latestDay, price: summary?.latestPurchase?.comparablePrice)
        }
    }

    private func sortedRows(_ rows: [ProductRow], products: [Product]) -> [ProductRow] {
        let productsByID = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0) })
        let entries = rows.compactMap { row in productsByID[row.id].map { (row: row, product: $0) } }
        // 絞り込みに合う新規商品だけを、追加が新しい順に先頭へ並べる
        let newOrder = Dictionary(uniqueKeysWithValues: newlyAddedProductIDs.reversed().enumerated().map { ($0.element, $0.offset) })
        return entries.sorted { lhs, rhs in
            let left = newOrder[lhs.row.id] ?? Int.max
            let right = newOrder[rhs.row.id] ?? Int.max
            if left != right { return left < right }
            return ordered(lhs.row, rhs.row, products: (lhs.product, rhs.product))
        }.map { $0.row }
    }

    private func ordered(_ lhs: ProductRow, _ rhs: ProductRow, products: (Product, Product)) -> Bool {
        switch sortOrder {
        case .manual:
            return manualPrecedes(products.0, products.1)
        case .purchases:
            if lhs.purchases != rhs.purchases { return sortAscending ? lhs.purchases < rhs.purchases : rhs.purchases < lhs.purchases }
        case .recordDay:
            // 未記録の商品は古い順では先頭、新しい順では末尾に置く
            switch (lhs.latestDay, rhs.latestDay) {
            case let (left?, right?) where left != right: return sortAscending ? left < right : right < left
            case (_?, nil): return !sortAscending
            case (nil, _?): return sortAscending
            default: break
            }
        }
        return namePrecedes(products.0, products.1)
    }

    private func namePrecedes(_ lhs: Product, _ rhs: Product) -> Bool {
        let order = lhs.name.localizedStandardCompare(rhs.name)
        return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
    }

    private func manualPrecedes(_ lhs: Product, _ rhs: Product) -> Bool {
        let left = lhs.manualOrder ?? Int.max
        let right = rhs.manualOrder ?? Int.max
        return left == right ? namePrecedes(lhs, rhs) : left < right
    }

    private func toggleProductEditMode() {
        searchFocused = false
        withAnimation { productEditMode = productEditMode.isEditing ? .inactive : .active }
    }

    private func moveProducts(_ source: IndexSet, to destination: Int, in rows: [Product]) {
        var moved = rows
        moved.move(fromOffsets: source, toOffset: destination)
        let originalIDs = rows.map(\.id)
        guard moved.map(\.id) != originalIDs else { return }
        let visibleIDs = Set(originalIDs)
        var replacement = moved.makeIterator()

        // 絞り込み中は表示中の商品の位置だけを入れ替える
        for (index, product) in products.sorted(by: manualPrecedes).enumerated() {
            let item = visibleIDs.contains(product.id) ? replacement.next() ?? product : product
            if item.manualOrder != index { item.manualOrder = index }
        }
        do {
            try context.save()
            // ドラッグ後の順序を保存できたら、一時的な先頭表示を解除する
            newlyAddedProductIDs.removeAll()
            catalogRows = sortedRows(catalogRows, products: products)
            reorderError = false
        } catch {
            context.rollback()
            reorderError = true
        }
    }

    @ViewBuilder
    private func productButton(_ product: Product, price: Decimal?, isReordering: Bool = false) -> some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            if isReordering {
                Text(product.name).font(.headline).oneLineName()
            } else {
                HStack(spacing: 8) {
                    Text(product.name).font(.headline).oneLineName().frame(maxWidth: .infinity, alignment: .leading)
                    if !product.archived { catalogPrice(price) }
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                .frame(minHeight: 44)
            }
            if let memo = product.memo, !memo.isEmpty {
                // メモは買い値の下でセル幅いっぱいに折り返す
                Text(memo).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

        if isReordering {
            content
        } else {
            // 商品名・価格・メモ・余白を一つのボタンにまとめる
            Button {
                searchFocused = false
                path.append(Page.priceHistory(product.id))
            } label: {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(product.name)の価格の推移"))
            .accessibilityValue(Text(verbatim: [price.map(yen), product.memo]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "、")))
        }
    }

    private func catalogPrice(_ price: Decimal?) -> some View {
        // 購入記録のない商品も金額欄の幅を保ち、表示は空欄にする
        (price.map { yenText($0) } ?? Text(verbatim: ""))
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.55)
            .padding(.horizontal, 12)
            .frame(minWidth: 100, minHeight: 44)
            // 商品行全体で遷移するため、金額は文字だけで表示する
            .foregroundStyle(.primary)
            .layoutPriority(1)
    }

    private var tagsForNewProduct: [String] {
        guard case .tag(let key) = tagFilter else { return [] }
        return availableTags.filter { searchKey($0) == key }
    }

    private var newProductName: String? {
        // 入力が空か、同名の商品がある場合は追加できないようにする
        let name = clean(search)
        let key = searchKey(name)
        guard (1...16).contains(name.count), !products.contains(where: { searchKey($0.name) == key }) else { return nil }
        return name
    }

    private func addProduct() {
        guard let name = newProductName else { return }
        searchFocused = false
        // 上限に達しても追加ボタンは押せるようにして、理由と有料プランの検討状況を伝える
        do {
            guard try context.hasActiveProductSlot() else {
                showingProductLimit = true
                return
            }
        } catch {
            editorRequest = CatalogEditRequest(name: name)
            return
        }
        let product = Product(name: name)
        product.tags = tagsForNewProduct
        if context.saveNew(product, changes: .products) {
            showNewProductFirst(product)
            openProduct(product)
        } else {
            editorRequest = CatalogEditRequest(name: name)
        }
    }

    private func showNewProductFirst(_ product: Product) {
        // 検索を解除すると、追加された商品と既存の商品を同じ一覧で確認できる
        newlyAddedProductIDs.append(product.id)
        catalogRows = sortedRows(catalogRows, products: products)
        search = ""
    }

    private func openProduct(_ product: Product) {
        searchFocused = false
        path.append(Page.editProduct(product.id, fromPriceHistory: false))
    }

    private func purchaseEditor(for product: Product) -> some View {
        // 買い値の記録でも、商品ごとに最後に選んだ店舗と税率を引き継ぐ
        let history = records.filter { $0.productID == product.id }
        let priorStore = product.preferredStore(in: stores, history: history)
        let priorRate = product.priceTaxRate == nil
            ? history.filter { !$0.isDirect }.sorted { ($1.day, $1.createdAt) < ($0.day, $0.createdAt) }
                .lazy.compactMap { $0.input?.rate }.first : nil
        return PriceEditor(product: product, priorStore: priorStore, priorRate: priorRate, recordsPurchase: true) { EmptyView() }
    }
}

// 商品一覧と商品編集で、見出しのヘルプボタンの外観をそろえる
private func panelHelpButton(_ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: "questionmark.circle")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(width: 36, height: 32, alignment: .leading)
            .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(Text(label))
}

struct ProductEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    private static let memoLimit = 200
    private static let archiveTitle: LocalizedStringKey = "アーカイブ（非表示にする）"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \ProductTag.name) private var registeredTags: [ProductTag]
    private let product: Product?
    private let initialName: String
    // 画面遷移で開いた場合は親のナビゲーションを使う
    private let isPushed: Bool
    private let onDelete: (() -> Void)?
    private let onSave: (Product) -> Void
    @State private var name: String
    @State private var memo: String
    @State private var tags: [String]
    @State private var newTagNames: [String] = []
    @State private var availableTagNames: [String] = []
    @State private var initialTags: [String]
    @State private var tagSearch = ""
    @FocusState private var tagSearchFocused: Bool
    @State private var archived: Bool
    @State private var showingArchiveHelp = false
    @State private var showingTagHelp = false
    @State private var showingTagManagement = false
    @State private var confirmingProductDeletion = false
    @State private var showingRestoreLimit = false
    @State private var error: String?

    init(product: Product? = nil, name: String = "", initialTags: [String] = [],
         isPushed: Bool = false,
         onDelete: (() -> Void)? = nil,
         onSave: @escaping (Product) -> Void = { _ in }) {
        self.product = product
        self.initialName = name
        self.isPushed = isPushed
        self.onDelete = onDelete
        self.onSave = onSave
        _name = State(initialValue: product?.name ?? name)
        _memo = State(initialValue: product?.memo ?? "")
        _tags = State(initialValue: product?.tags ?? initialTags)
        _initialTags = State(initialValue: initialTags)
        _archived = State(initialValue: product?.archived ?? false)
    }

    private var hasChanges: Bool {
        // 名前・メモ・タグ・アーカイブの保存前の変更だけを確認する
        clean(name) != clean(product?.name ?? initialName)
            || memoToSave != clean(product?.memo ?? "")
            || Set(tags.map(searchKey)) != Set((product?.tags ?? initialTags).map(searchKey))
            || archived != (product?.archived ?? false)
            || !newTagNames.isEmpty
    }

    private var memoToSave: String {
        // 200文字に収めてから前後の空白・改行を除き、途中の改行は残す
        clean(String(memo.prefix(Self.memoLimit)))
    }

    var body: some View {
        Group {
            if isPushed {
                editorForm
            } else {
                NavigationStack { editorForm }
            }
        }
        .onAppear(perform: refreshTagChoices)
        .onChange(of: newTagNames) { refreshTagChoices() }
        .onReceive(NotificationCenter.default.publisher(for: CatalogChanges.didSave, object: context).receive(on: RunLoop.main)) { notification in
            if !CatalogChanges.inNotification(notification).intersection([.products, .tags]).isEmpty { refreshTagChoices() }
        }
        .sheet(isPresented: $showingTagHelp) {
            HelpTextSheet(text: """
                **既存のタグを付ける**
                タグ名をタップすると選択でき、もう一度タップすると外せます。一つの商品に複数のタグを付けられます。選び終えたら商品編集画面の「保存」をタップします。

                **新しいタグを登録して付ける**
                「探して無ければ追加」に16文字以内のタグ名を入力します。同じ名前のタグがなければ、右の「＋」をタップします。追加したタグは選択済みになるので、商品編集画面の「保存」をタップして登録と割り当てを確定します。
                """)
        }
        .sheet(isPresented: $showingArchiveHelp) {
            HelpTextSheet(text: """
                **アーカイブとは**
                しばらく買わない商品を通常の商品欄から外し、表示中の枠を空けられます。商品名やタグで引き続き探すことができ、価格履歴は「アーカイブ（非表示）」から商品を開いて確認できます。

                **検索候補に戻すには**
                「アーカイブ（非表示）」から商品を開き、「アーカイブ（非表示にする）」をオフにして保存してください。上限に達している場合は、表示中の別の商品を先にアーカイブしてください。
                """)
        }
        .sheet(isPresented: $showingTagManagement) {
            TagManagementSheet(draftNames: $newTagNames) { edit in
                // シートで変更したマスターと、保存前の選択状態を揃える
                tags = edit.applying(to: tags)
                initialTags = edit.applying(to: initialTags)
            }
        }
    }

    private var editorForm: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    // 入力欄を淡い背景で区切り、空欄には項目名を表示する
                    OneLineNameField(title: "商品名", text: $name, prompt: Text("商品名").foregroundColor(.secondary))
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(SokonePalette(colorScheme: colorScheme).skyBackground, in: RoundedRectangle(cornerRadius: 10))
                    if 16 < clean(name).count {
                        Text("商品名は16文字以内で入力してください").font(.caption).foregroundStyle(.red)
                    }
                    MemoField(text: $memo, limit: Self.memoLimit)
                }
            } header: {
                panelHeading("商品")
            }
            tagSection
            if product != nil {
                Section {
                    HStack(spacing: 6) {
                        // 狭い画面でも改行や省略を避け、必要な場合だけ文字を縮める
                        Text(Self.archiveTitle)
                            .lineLimit(1)
                            .minimumScaleFactor(0.2)
                            .allowsTightening(true)
                            .accessibilityHidden(true)
                        // ヘルプとスイッチを独立して操作できるようにする
                        Button {
                            showingArchiveHelp = true
                        } label: {
                            Image(systemName: "questionmark.circle")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("アーカイブのヘルプ")
                        Spacer(minLength: 0)
                        Toggle(Self.archiveTitle, isOn: archiveSelection)
                            .labelsHidden()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if product?.archived == true, archived {
                // 保存済みのアーカイブがオンのときだけ削除できる
                Section {
                    Button("この商品を削除する", role: .destructive) {
                        confirmingProductDeletion = true
                    }
                    .foregroundStyle(.red)
                }
            }
        }
        .confirmationDialog("この商品を削除しますか？", isPresented: $confirmingProductDeletion,
                            titleVisibility: .visible) {
            Button("削除する", role: .destructive, action: deleteProduct)
            Button("キャンセル", role: .cancel) {}
        } message: {
            if let product {
                Text("「\(product.name)」と、その商品のすべての価格記録が削除されます。この操作は取り消せません。")
            }
        }
        .alert("アーカイブを解除できません", isPresented: $showingRestoreLimit) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\(Product.registrationLimitMessage)。解除するには、表示中の別の商品を先にアーカイブしてください。\n\n整理したい場合は、アーカイブ済みの商品を削除できます。削除すると、その商品の価格記録も消えます。")
        }
        .sokoneListBackground()
        // 登録済みの商品を開いたときだけタイトルに編集アイコンを付ける
        .modifier(EditorNavigation(title: product == nil ? "商品を追加" : "商品編集",
                                   titleIcon: product == nil ? nil : "square.and.pencil",
                                   hasChanges: hasChanges, showsCloseButton: !isPushed,
                                   canSave: (1...16).contains(clean(name).count),
                                   onCancel: { dismiss() }, onSave: save))
    }

    private func refreshTagChoices() {
        // 未保存の追加を候補に含め、検索文字だけが変わったときは並べ替えない
        let draftNames = newTagNames + tags + (product?.tags ?? [])
        if let choices = try? context.fetchCatalogTags(including: draftNames) {
            availableTagNames = choices.map(\.name)
        }
    }

    private var tagSection: some View {
        let candidate = clean(tagSearch)
        let keyword = searchKey(candidate)
        let selected = Set(tags.map(searchKey))
        let known = availableTagNames
        // タグ候補も商品・店舗と同じ表記ゆれを吸収する
        let query = CatalogSearchQuery(candidate)
        let visibleTags = known.filter { query.matches($0) }
        let atLimit = ProductTagLimit.maximum <= known.count
        let canAdd = !atLimit && isValidProductTagName(candidate)
            && !selected.contains(keyword) && !known.contains { searchKey($0) == keyword }
        return Section {
            CatalogSearchBar(text: $tagSearch, focused: $tagSearchFocused,
                             searchLabel: "タグを探して無ければ追加", addLabel: "タグを追加", canAdd: canAdd) {
                newTagNames.append(candidate)
                tags.append(candidate)
                tagSearch = ""
            }
            if !visibleTags.isEmpty {
                // 折り返しても利用件数順を保ち、同じ位置で選択と解除を切り替える
                AZFlowLayout(spacing: CompactCatalogSpacing.horizontal, rowSpacing: CompactCatalogSpacing.vertical,
                             alignment: .leading) {
                    ForEach(visibleTags, id: \.self) { tag in
                        let key = searchKey(tag)
                        CatalogCapsule(title: tag, selected: selected.contains(key),
                                       minHeight: CompactCatalogSpacing.minimumHeight, style: .lemon) {
                            if selected.contains(key) {
                                tags.removeAll { searchKey($0) == key }
                            } else {
                                tags.append(tag)
                                tagSearch = ""
                            }
                        }
                    }
                }
            }
        } header: {
            HStack(spacing: 7) {
                panelHeading("タグ")
                panelHelpButton("タグ登録のヘルプ") {
                    tagSearchFocused = false
                    showingTagHelp = true
                }
                Spacer()
                TagEditButton { showingTagManagement = true }
            }
        } footer: {
            if atLimit { Text(ProductTagLimit.message) }
        }
    }

    private var archiveSelection: Binding<Bool> {
        Binding(get: { archived }, set: { newValue in
            // 解除を試みた時点で空き枠を確認し、上限ではオンのまま案内する
            if !newValue, product?.archived == true {
                do {
                    guard try context.hasActiveProductSlot() else {
                        showingRestoreLimit = true
                        return
                    }
                } catch {
                    self.error = "表示中の商品数を確認できませんでした"
                    return
                }
            }
            archived = newValue
        })
    }

    private func deleteProduct() {
        guard let product, product.archived, archived else { return }
        do {
            try context.deleteProduct(product)
            if let onDelete { onDelete() } else { dismiss() }
        } catch {
            self.error = "商品を削除できませんでした"
        }
    }

    private func save() {
        // 商品編集の保存では、登録済みの容量や定価を上書きしない
        let item = product ?? Product(name: clean(name))
        // 旧データの割り当てを外すときも、タグ名をマスターに移して残す
        let registeredKeys = Set(registeredTags.map(\.key))
        let namesToKeep = catalogTags([], including: item.tags + tags + newTagNames).map(\.name)
        do {
            // 新規登録とアーカイブ解除のときだけ、保存直前にも空き枠を確認する
            if try !context.canSaveProduct(product, archived: archived) {
                if product == nil {
                    error = Product.registrationLimitMessage
                } else {
                    archived = true
                    showingRestoreLimit = true
                }
                return
            }
            if !newTagNames.isEmpty {
                // 入力中にタグ一覧が変わった場合に備え、保存時にも上限を確認する
                let existing = try ProductTagLimit.savedKeys(in: context)
                guard ProductTagLimit.allowsAdding(namesToKeep, to: existing) else {
                    error = ProductTagLimit.message
                    return
                }
            }
            let newMasters = namesToKeep.filter { !registeredKeys.contains(searchKey($0)) }
            var changes: CatalogChanges = []
            // メモだけを変更した場合は、一覧の集計をやり直さない
            if product == nil || item.name != clean(name) || item.archived != archived { changes.insert(.products) }
            if item.tags != tags || !newMasters.isEmpty { changes.insert(.tags) }
            for name in newMasters {
                context.insert(ProductTag(name: name))
            }
            item.name = clean(name)
            let savedMemo = memoToSave
            item.memo = savedMemo.isEmpty ? nil : savedMemo
            item.tags = tags
            item.archived = archived
            if product == nil { context.insert(item) }
            try context.saveCatalogChanges(changes)
            onSave(item)
            dismiss()
        } catch {
            context.rollback()
            self.error = "商品を保存できませんでした"
        }
    }
}

// 商品とタグの検索欄で、カプセルと追加ボタンの配置を揃える
struct CatalogSearchBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    let searchLabel: LocalizedStringKey
    let addLabel: LocalizedStringKey
    let canAdd: Bool
    var onSubmit: (() -> Void)? = nil
    let onAdd: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var promptSize: CGFloat = 15
    @State private var fieldID = 0

    var body: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(colors.skyText).accessibilityHidden(true)
                searchField
                if !text.isEmpty {
                    Button(action: clear) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("検索を消去")
                }
            }
            .padding(.horizontal, 10)
            // 検索欄は明るい面と空色の枠で、一覧やシートでも同じ見た目にする
            .background(colors.controlSurface, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(colors.skyText.opacity(focused.wrappedValue ? 0.56 : 0.24))
                    .allowsHitTesting(false)
            }

            Button(action: onAdd) {
                Label(addLabel, systemImage: "plus.circle.fill").labelStyle(.iconOnly)
                    .font(.title2)
                    // 追加できる状態は濃い青で示す
                    .foregroundStyle(colors.skyText.opacity(canAdd ? 1 : 0.38))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(!canAdd)
        }
    }

    private var searchField: some View {
        let currentID = fieldID
        let query = Binding(get: { text }, set: { value in
            // クリア前の入力欄から遅れて届いた変換結果は反映しない
            if currentID == fieldID { text = value }
        })
        return TextField(searchLabel, text: query,
                         prompt: Text("探して無ければ追加").font(.system(size: min(promptSize, 19))).foregroundColor(.secondary))
            .focused(focused)
            .submitLabel(onSubmit == nil ? .search : .done)
            .onSubmit {
                focused.wrappedValue = false
                onSubmit?()
            }
            .frame(minHeight: 44)
            .id(currentID)
    }

    private func clear() {
        // 入力欄を作り直し、日本語キーボードの変換途中の文字も消す
        fieldID += 1
        focused.wrappedValue = false
        text = ""
    }
}

struct StoreEditor: View {
    private enum Field: Hashable { case name, address, phone }
    private static let archiveTitle: LocalizedStringKey = "アーカイブ（非表示にする）"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    private let store: Store?
    private let onSave: (Store) -> Void
    @State private var name: String
    @State private var address: String
    @State private var phone: String
    @State private var archived: Bool
    @State private var error: String?
    @State private var showingArchiveHelp = false
    @State private var confirmingStoreDeletion = false
    @FocusState private var focusedField: Field?

    private var canSave: Bool {
        // 「未選択」は固定候補の名前として予約し、同名の既存データは編集できる
        let key = searchKey(name)
        return (1...16).contains(clean(name).count)
            && (key != searchKey(Store.unknownName) || key == store.map { searchKey($0.name) })
    }

    init(store: Store? = nil, name: String = "", onSave: @escaping (Store) -> Void = { _ in }) {
        self.store = store
        self.onSave = onSave
        _name = State(initialValue: store?.name ?? name)
        _address = State(initialValue: store?.address ?? "")
        _phone = State(initialValue: store?.phone ?? "")
        _archived = State(initialValue: store?.archived ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            storeInfo
            if store != nil {
                archiveRow
                    .padding(.horizontal, 16)
                    .frame(minHeight: 48)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            }
            if let error { Text(error).foregroundStyle(.red) }
            if let store, store.archived, archived {
                // 保存済みのアーカイブがオンのときだけ、末尾に削除操作を出す
                Button(role: .destructive) {
                    focusedField = nil
                    confirmingStoreDeletion = true
                } label: {
                    Text("この店舗を削除する")
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                .confirmationDialog("この店舗を削除しますか？", isPresented: $confirmingStoreDeletion,
                                    titleVisibility: .visible) {
                    Button("削除する", role: .destructive, action: deleteStore)
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("「\(store.name)」と、その店舗のすべての価格記録が削除されます。この操作は取り消せません。")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save).disabled(!canSave)
            }
        }
    }

    private var storeInfo: some View {
        let nameLength = clean(name).count
        return VStack(alignment: .leading, spacing: 8) {
            panelHeading("店舗情報").padding(.leading, 16)
            VStack(alignment: .leading, spacing: 0) {
                OneLineNameField(title: "店舗名", text: $name)
                    .focused($focusedField, equals: .name)
                    .frame(minHeight: 48)
                if 16 < nameLength {
                    Text("16文字以内に短くしてください（\(nameLength)文字）")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.bottom, 6)
                }
                Divider()
                TextField("住所", text: $address).textContentType(.fullStreetAddress)
                    .focused($focusedField, equals: .address)
                    .frame(minHeight: 48)
                Divider()
                TextField("電話番号", text: $phone).keyboardType(.phonePad).textContentType(.telephoneNumber)
                    .focused($focusedField, equals: .phone)
                    .frame(minHeight: 48)
            }
            .padding(.horizontal, 16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private var archiveRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(Self.archiveTitle).oneLineName().accessibilityHidden(true)
                panelHelpButton("アーカイブのヘルプ") {
                    focusedField = nil
                    showingArchiveHelp.toggle()
                }
                .accessibilityValue(showingArchiveHelp ? Text("展開中") : Text("折りたたみ中"))
                Spacer(minLength: 0)
                Toggle(Self.archiveTitle, isOn: $archived)
                    .labelsHidden()
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(minHeight: 48)
            if showingArchiveHelp {
                // 編集中の入力を保ったまま、スイッチの下で説明を読めるようにする
                Text("アーカイブすると新しい記録の店舗候補から外れます。保存済みの記録には店舗名が残ります。候補に戻すには、アーカイブをオフにして保存します。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
            }
        }
    }

    private func deleteStore() {
        guard let store, store.archived, archived else { return }
        do {
            try context.deleteStore(store)
            dismiss()
        } catch {
            self.error = "店舗を削除できませんでした"
        }
    }

    private func save() {
        guard canSave else { return }
        let item = store ?? Store(name: clean(name))
        // 電話番号だけの変更は店舗一覧の表示や順序に影響しない
        let affectsCatalog = store == nil || item.name != clean(name) || item.address != clean(address) || item.archived != archived
        item.name = clean(name)
        item.address = clean(address)
        item.phone = clean(phone)
        item.archived = archived
        if store == nil { context.insert(item) }
        do {
            try context.saveCatalogChanges(affectsCatalog ? .stores : [])
            onSave(item)
            // 追加した店舗は選択コールバックでシートを閉じ、既存の店舗は編集元の一覧へ戻る
            if store != nil { dismiss() }
        } catch {
            context.rollback()
            self.error = "店舗を保存できませんでした"
        }
    }
}

// MARK: - 設定

/// App Store の評価ページに使う ID。公開前で ID が無いあいだは、OS の評価依頼で代用する
private let appStoreID: String? = nil
/// 取扱説明のページ
private let guideURLString = "https://docs.azukid.com/jp/sumpo/Sokone/sokone.html"

/// 設定画面。バックアップの書き出し・読み込みと、アプリの情報をまとめる
private struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var locationAuthorization: CLAuthorizationStatus = .notDetermined

    // iOSが返す位置情報の許可状態を設定ボタンの下段に表示する
    private var locationAuthorizationNote: LocalizedStringKey {
        switch locationAuthorization {
        case .notDetermined: "現在の許可：確認が必要"
        case .restricted: "現在の許可：制限あり"
        case .denied: "現在の許可：なし"
        case .authorizedAlways: "現在の許可：常に許可"
        case .authorizedWhenInUse: "現在の許可：アプリの使用中"
        @unknown default: "現在の許可：確認できません"
        }
    }

    private var versionLine: String? {
        // 表示用バージョンとビルド番号をドットでつなぐ
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return nil }
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return "Version \(short)" }
        return "Version \(short).\(build)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        // 位置情報の許可はiOSのアプリ設定から変更する
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        // 位置情報の許可設定と用途をひとつのセルにまとめる
                        SettingsRowLabel(title: "位置情報取得の許可設定", systemImage: "location",
                                         note: locationAuthorizationNote, detail: "店舗の自動選択に使用します")
                    }
                }
                RecordRetentionSettingsSection()
                Section {
                    BackupExportRow()
                    BackupImportRow()
                } header: {
                    panelHeading("バックアップ")
                }
                Section {
                    GuideRow()
                    ReviewRow()
                } header: {
                    panelHeading("アプリについて")
                } footer: {
                    if let versionLine {
                        Text(versionLine)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 16)
                    }
                }
            }
            .sokoneListBackground()
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: scenePhase, initial: true) { _, phase in
                // シートを開いた時と、iOSの設定から戻った時に許可状態を読み直す
                if phase == .active { locationAuthorization = CLLocationManager().authorizationStatus }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly) }
                }
            }
        }
    }
}

private struct RecordRetentionSettingsSection: View {
    @Environment(\.modelContext) private var context
    @AppStorage(RecordRetention.reviewedKey) private var reviewed = false
    @AppStorage(RecordRetention.lastCheckedDayKey) private var checkedDay = 0
    @State private var expiredCount = 0
    @State private var confirmingCleanup = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            // 記録プランへの導線を保存期間の説明と同じパネルにまとめる
            NavigationLink {
                RecordPlanSettings()
            } label: {
                SettingsRowLabel(title: "記録プラン・購入の復元", systemImage: "star")
            }
            // 自動削除の前にバックアップを残せることを伝える
            Text("すべてのプランで、価格記録は記録日から3年間保存します。3年より前の記録は自動で削除するので、必要であればバックアップしてください。")
                .font(.subheadline)
            if !reviewed, 0 < expiredCount {
                Text("保存期間外の記録が\(expiredCount)件あります。必要な場合は、下の「バックアップ」から先に書き出してください。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(role: .destructive) {
                    confirmingCleanup = true
                } label: {
                    Text("期間外の記録を整理する").foregroundStyle(Color.primary)
                }
            }
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(Color.primary)
            }
        } header: {
            // 記録プランと保存期間を同じ見出しにまとめる
            panelHeading("価格記録の制限プラン")
        }
        .task {
            guard !reviewed else { return }
            do {
                expiredCount = try context.expiredRecordCount(before: RecordRetention.cutoff())
            } catch {
                errorMessage = "保存期間外の記録を確認できませんでした。"
            }
        }
        .confirmationDialog("保存期間外の記録を削除しますか？",
                            isPresented: $confirmingCleanup, titleVisibility: .visible) {
            Button("削除して自動整理を始める", role: .destructive, action: confirmCleanup)
        } message: {
            Text("過去3年より前の価格記録を削除します。次回からは自動で整理します。")
        }
    }

    private func confirmCleanup() {
        // 別の変更を巻き戻さないよう、保存前の操作が残っている間は整理を待つ
        guard !context.hasChanges else {
            errorMessage = "ほかの変更の保存が終わってから、もう一度お試しください。"
            return
        }
        let now = Date.now
        do {
            _ = try context.pruneExpiredRecords(before: RecordRetention.cutoff(on: now))
            reviewed = true
            checkedDay = RecordDay.key(now)
            expiredCount = 0
            errorMessage = nil
        } catch {
            errorMessage = "期間外の記録を整理できませんでした。"
        }
    }
}

/// 設定画面の操作行。アイコン・太字の見出し・補足を並べる
private struct SettingsRowLabel: View {
    let title: LocalizedStringKey
    let systemImage: String
    var note: LocalizedStringKey?
    var detail: LocalizedStringKey?
    var busy = false

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    // ボタンの青はアイコンに使い、文字はシステムの文字色にそろえる
                    Text(title).font(.body.weight(.bold)).foregroundStyle(Color.primary)
                    if busy { ProgressView().scaleEffect(0.8) }
                }
                if let note {
                    Text(note).font(.footnote).foregroundStyle(Color.secondary)
                }
                if let detail {
                    Text(detail).font(.footnote).foregroundStyle(Color.secondary)
                }
            }
        } icon: {
            Image(systemName: systemImage)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: バックアップ

/// バックアップファイルの中身。端末に保存している全項目をそのまま持つ
/// 全ての記録を1つのファイルに書き出し、共有シートで保存先を選んでもらう
private struct BackupExportRow: View {
    @Environment(\.modelContext) private var modelContext
    @State private var shareURL: URL?
    @State private var errorMessage: String?
    @State private var isExporting = false

    var body: some View {
        Button(action: startExport) {
            SettingsRowLabel(title: isExporting ? "書き出し中…" : "全ての記録を書き出す（バックアップ）",
                             systemImage: "square.and.arrow.up",
                             note: "機種変更のときは、このファイルを新しい端末で読み込みます",
                             busy: isExporting)
        }
        .disabled(isExporting)
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { cleanup() } })) {
            if let shareURL {
                ActivityView(activityItems: [shareURL]).ignoresSafeArea()
                    .opaqueSheetBackground(.systemBackground)
            }
        }
        .alert("書き出せませんでした", isPresented: Binding(get: { errorMessage != nil },
                                                    set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func startExport() {
        guard !isExporting else { return }
        isExporting = true
        Task {
            do {
                // modelContext はメインアクターのため、読み出しはここで行う
                let backup = try SokoneBackup.snapshot(in: modelContext)
                // JSON への変換とファイル書き込みは画面を止めないよう裏で行う
                shareURL = try await Task.detached(priority: .userInitiated) {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    let data = try encoder.encode(backup)
                    let formatter = DateFormatter()
                    // ファイル名は端末の言語・暦の設定に左右されず、西暦の数字で付ける
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.calendar = Calendar(identifier: .gregorian)
                    formatter.dateFormat = "yyyyMMdd_HHmmss"
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent("Sokone_Backup_\(formatter.string(from: .now))")
                        .appendingPathExtension("json")
                    try data.write(to: url, options: [.atomic])
                    return url
                }.value
            } catch {
                errorMessage = error.localizedDescription
            }
            isExporting = false
        }
    }

    private func cleanup() {
        // 共有を終えたら一時ファイルを消す
        if let shareURL { try? FileManager.default.removeItem(at: shareURL) }
        shareURL = nil
    }
}

/// バックアップを読み込む。同じ記録は上書きし、無い記録は追加する
private struct BackupImportRow: View {
    @Environment(\.modelContext) private var modelContext
    @State private var isPresentingImporter = false
    @State private var result: ImportResult?
    @State private var pendingImport: PendingImport?

    private struct PendingImport {
        let backup: SokoneBackup
        let cutoff: Int
        let expiredCount: Int
    }

    private struct ImportResult: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    var body: some View {
        Button { isPresentingImporter = true } label: {
            SettingsRowLabel(title: "バックアップを読み込む", systemImage: "square.and.arrow.down",
                             note: "同じ記録は上書きし、無い記録は追加します")
        }
        .fileImporter(isPresented: $isPresentingImporter, allowedContentTypes: [.json],
                      allowsMultipleSelection: false) { selection in
            switch selection {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    let backup = try SokoneBackup.decode(readData(from: url))
                    let cutoff = RecordRetention.cutoff()
                    let expiredCount = backup.expiredRecordCount(before: cutoff)
                    if 0 < expiredCount {
                        // 保存期間外の件数を示し、確認するまで取り込みを始めない
                        pendingImport = .init(backup: backup, cutoff: cutoff, expiredCount: expiredCount)
                    } else {
                        importBackup(backup, cutoff: cutoff, excluded: 0)
                    }
                } catch {
                    result = .init(title: "読み込めませんでした", message: error.localizedDescription)
                }
            case .failure(let error):
                result = .init(title: "読み込めませんでした", message: error.localizedDescription)
            }
        }
        .confirmationDialog("保存期間より古い記録があります", isPresented: Binding(
            get: { pendingImport != nil },
            set: { if !$0 { pendingImport = nil } }
        ), titleVisibility: .visible, presenting: pendingImport) { pending in
            Button("過去3年分を読み込む") {
                importBackup(pending.backup, cutoff: pending.cutoff, excluded: pending.expiredCount)
            }
            Button("キャンセル", role: .cancel) {}
        } message: { pending in
            Text("3年より前の価格記録が\(pending.expiredCount)件あります。これらを除いた価格記録と、商品・店舗・タグを読み込みます。バックアップファイルと端末にある古い記録はそのままです。")
        }
        .alert(item: $result) { result in
            Alert(title: Text(result.title), message: Text(result.message), dismissButton: .default(Text("OK")))
        }
    }

    /// iCloud Drive などの外部ファイルも読めるよう、ファイル協調を通して一時領域へ写してから読む
    private func readData(from url: URL) throws -> Data {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let fileManager = FileManager.default
        let temporaryURL = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fileManager.removeItem(at: temporaryURL) }
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readingURL in
            do { try fileManager.copyItem(at: readingURL, to: temporaryURL) } catch { copyError = error }
        }
        if let coordinatorError { throw coordinatorError }
        if let copyError { throw copyError }
        return try Data(contentsOf: temporaryURL)
    }

    private func importBackup(_ backup: SokoneBackup, cutoff: Int, excluded: Int) {
        do {
            let stats = try backup.restore(in: modelContext, keepingRecordsFrom: cutoff)
            var message = "商品 \(stats.productCount)件・店舗 \(stats.storeCount)件\n\n価格の記録 \(stats.recordAdded + stats.recordUpdated)件（追加 \(stats.recordAdded)・上書き \(stats.recordUpdated)）"
            if 0 < excluded { message += "\n保存期間外のため除外 \(excluded)件" }
            result = .init(title: "読み込みました", message: message)
        } catch {
            result = .init(title: "読み込めませんでした", message: error.localizedDescription)
        }
    }
}

/// 共有シート
private struct ActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: アプリについて

/// 取扱説明をアプリ内の Safari で開く。ページが見つからないときは知らせる
private struct GuideRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var guideURL: URL?
    @State private var isChecking = false
    @State private var showsUnavailable = false

    var body: some View {
        Button { Task { await openGuide() } } label: {
            SettingsRowLabel(title: "取扱説明", systemImage: "book", busy: isChecking)
        }
        .disabled(isChecking)
        .sheet(isPresented: Binding(get: { guideURL != nil }, set: { if !$0 { guideURL = nil } })) {
            if let guideURL {
                SafariView(url: guideURL).ignoresSafeArea()
                    .opaqueSheetBackground(.systemBackground)
            }
        }
        .alert("取扱説明を開けませんでした", isPresented: $showsUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("通信できる状態で、もう一度お試しください")
        }
    }

    /// 文字の大きさを取扱説明のページへ渡す
    private var url: URL? {
        guard var components = URLComponents(string: guideURLString) else { return nil }
        let scale = dynamicTypeSize <= .xLarge ? "standard" : dynamicTypeSize <= .xxxLarge ? "large" : "xLarge"
        components.queryItems = [URLQueryItem(name: "fontScale", value: scale)]
        return components.url
    }

    @MainActor
    private func openGuide() async {
        guard !isChecking, let url else { return }
        isChecking = true
        defer { isChecking = false }
        // 開く前にページがあるかを確かめ、無ければ空のページを見せずに知らせる
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        let available: Bool
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            available = ((response as? HTTPURLResponse)?.statusCode ?? 200) < 400
        } catch {
            available = false
        }
        if available { guideURL = url } else { showsUnavailable = true }
    }
}

private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// アプリを評価する。App Store のレビュー入力欄を直接開く
private struct ReviewRow: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        Button {
            // requestReview は表示するかを OS が決めるため、ID があれば App Store を直接開く
            if let appStoreID, let url = URL(string: "itms-apps://apps.apple.com/app/id\(appStoreID)?action=write-review") {
                openURL(url)
            } else {
                requestReview()
            }
        } label: {
            SettingsRowLabel(title: "アプリを評価する", systemImage: "star",
                             note: "ご要望やご提案もレビューにお書きください")
        }
    }
}
