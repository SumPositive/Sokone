//
//  商品と店舗の一覧・編集
//  同名の候補を容量と住所で見分けられるようにする
//

import AVFoundation
import Combine
import CoreLocation
import Observation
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
    // 店舗の選択と編集で、紐づく商品数が多い順の一覧を使う
    func fetchCatalogStoreChoices() throws -> [CatalogChoice] {
        let stores = try fetch(FetchDescriptor<Store>())
        let records = try fetch(FetchDescriptor<PriceRecord>())
        return Store.choicesByReferenceCount(stores, records: records, prioritizeProductCount: true)
    }

    // 店舗編集では一覧の表示用データから保存済みの店舗を引き直す
    func fetchCatalogStore(id: UUID) throws -> Store? {
        try fetch(FetchDescriptor<Store>(predicate: #Predicate { $0.id == id })).first
    }

    // タグ候補は画面を開いたときや編集後に作り直す
    func fetchCatalogTags(including draftNames: [String]) throws -> [CatalogTag] {
        let products = try fetch(FetchDescriptor<Product>(sortBy: [SortDescriptor(\Product.name)]))
        let masters = try fetch(FetchDescriptor<ProductTag>(sortBy: [SortDescriptor(\ProductTag.name)]))
        return catalogTags(products, including: masters.map(\.name) + draftNames)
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

private func namePrecedes(_ lhs: Product, _ rhs: Product) -> Bool {
    let order = lhs.name.localizedStandardCompare(rhs.name)
    return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
}

// 未設定の商品も含め、表示と順序の採番で同じ指定順を使う
private func manualPrecedes(_ lhs: Product, _ rhs: Product) -> Bool {
    let left = lhs.manualOrder ?? Int.max
    let right = rhs.manualOrder ?? Int.max
    return left == right ? namePrecedes(lhs, rhs) : left < right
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
    // 初回は商品が見えるように2行に抑え、調整済みの行数は維持する
    @AppStorage("catalogTagPanelRows") private var preferredRows = 2
    @AppStorage("catalogTagPanelCollapsedRows") private var collapsedRows = 2
    @State private var displayedRows: Int?
    // 初回の計測前もタグのタップ領域を確保する
    @State private var rowHeight: CGFloat = 44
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
                       minHeight: 44, style: .lemon, horizontalInset: 10) { onSelect(filter) }
    }
}

struct CatalogHome: View {
    @Environment(RecordPlanStore.self) private var recordPlans
    private enum SortOrder: String, CaseIterable {
        // 保存済みの並べ替えを引き継ぐため、指定順の保存値は旧名称を使う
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
        let capacityDetail: String?
    }

    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \Product.name) private var products: [Product]
    @Query(sort: \Store.name) private var stores: [Store]
    // 並べ替えの設定がなければ、商品に保存された指定順で表示する
    @AppStorage("catalogSortOrder") private var sortOrder: SortOrder = .manual
    @AppStorage("catalogSortAscending") private var sortAscending = false
    @State private var catalogRows: [ProductRow] = []
    @State private var availableTags: [String] = []
    // 自動ソートでは追加直後だけ新規商品を先頭に出す
    @State private var newlyAddedProductIDs: [UUID] = []
    @State private var productEditMode: EditMode = .inactive
    @State private var reorderError = false
    @FocusState private var searchFocused: Bool
    @State private var path = NavigationPath()
    @State private var showingSettings = false
    @State private var search = ""
    @State private var tagFilter: TagFilter = .all
    @State private var editorRequest: CatalogEditRequest?
    @State private var productAdditionLimit: CatalogRegistrationLimit?
    @State private var showingRecordCountError = false
    @State private var showingProductCountError = false
    @State private var showingTagManagement = false
    @State private var showingTagHelp = false
    @State private var showingProductHelp = false

    private var activeProducts: [Product] { products.filter { !$0.archived } }

    // 一覧の入力やボタンの高さは保ち、標準行の上下余白だけを詰める
    private let compactRowInsets = EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)

    var body: some View {
        @Bindable var plans = recordPlans
        return VStack(spacing: 0) {
            // 画面遷移でバナーを読み直さないよう、ナビゲーション全体の上に置く
            if plans.showsAds {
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
                                                 onAddRecord: { beginPurchaseRecord(for: product) })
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
                    SettingsView(onTagEdit: updateTagFilter).opaqueSheetBackground()
                }
            }
            .clipped()
        }
        .sheet(item: $plans.offer, onDismiss: plans.resumePendingRecordStart) { offer in
            RecordLimitSheet(offer: offer)
        }
        .alert("記録の件数を確認できませんでした", isPresented: $showingRecordCountError) {
            Button("OK", role: .cancel) {}
        }
        .background(SokonePalette.canvas)
        .onAppear { refreshCatalog(.all) }
        .onReceive(NotificationCenter.default.publisher(for: CatalogChanges.didSave, object: context).receive(on: RunLoop.main)) { notification in
            refreshCatalog(CatalogChanges.inNotification(notification))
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
            // 検索と追加を先頭にまとめ、タグの表示行数に左右されないようにする
            Section {
                CatalogSearchBar(text: $search, focused: $searchFocused,
                                 searchLabel: "商品名・メモで検索", addLabel: "商品追加",
                                 onAdd: addProduct)
                    .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                    .listRowBackground(colors.skyBackground)
            }
            Section {
                CatalogTagPanel(tags: tags, selection: tagFilter) { filter in
                    tagFilter = tagFilter == filter ? .all : filter
                    searchFocused = false
                }
                .listRowInsets(compactRowInsets)
                .listRowBackground(colors.tagBackground)
            } header: {
                HStack(spacing: 7) {
                    // タグの用途を見出しで伝える
                    CatalogHeading("タグで絞る")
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
                .padding(.vertical, -4)
            }
            Section {
                // 並べ替えと商品行を同じセクションに入れ、ひとつのパネルにする
                productControls(showsPriceHeader: !rows.isEmpty && !productEditMode.isEditing)
                if reorderError { Text("商品順を保存できませんでした").foregroundStyle(.red) }
                if matching.isEmpty {
                    Text(products.isEmpty ? "商品がありません" : "条件に一致する商品がありません")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    if let product = activeByID[row.id] {
                        productButton(product, price: row.price, capacityDetail: row.capacityDetail,
                                      isReordering: productEditMode.isEditing)
                            .listRowInsets(compactRowInsets)
                    }
                }
                .onMove(perform: sortOrder == .manual ? { moveProducts($0, to: $1, in: rows.compactMap { activeByID[$0.id] }) } : nil)
            } header: {
                HStack(spacing: 7) {
                    // 絞り込み結果の一覧を示す
                    CatalogHeading("商品一覧")
                    panelHelpButton("商品登録のヘルプ") {
                        searchFocused = false
                        showingProductHelp = true
                    }
                    // 検索やタグによる絞り込み後の通常商品の件数を示す
                    Text("\(rows.count)件").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    if sortOrder == .manual && (1 < rows.count || productEditMode.isEditing) {
                        Button(productEditMode.isEditing ? "完了" : "並べ替え", action: toggleProductEditMode)
                            .font(.subheadline)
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
        // 検索欄の上に既定の上余白を設けず、ナビゲーションバーの直下から始める
        .contentMargins(.top, 0, for: .scrollContent)
        // 見出しの既定の最小の高さをなくし、見出しを引き上げた分だけパネルも上がるようにする
        .environment(\.defaultMinListHeaderHeight, 0)
        .environment(\.editMode, $productEditMode)
        .scrollDismissesKeyboard(.interactively)
        .catalogLimitAlert("商品登録の上限", limit: $productAdditionLimit)
        .alert("表示中の商品数を確認できませんでした", isPresented: $showingProductCountError) {
            Button("OK", role: .cancel) {}
        }
        .onChange(of: tags.map(searchKey)) { _, keys in
            if case .tag(let key) = tagFilter, !keys.contains(key) { tagFilter = .all }
        }
        .sheet(isPresented: $showingTagManagement) {
            TagManagementSheet(draftNames: .constant([]), onEdit: updateTagFilter)
        }
        .sheet(isPresented: $showingTagHelp) {
            // 一覧の絞り込みとタグ編集の操作を案内する
            HelpTextSheet(title: "タグのヘルプ", text: """
                **タグで絞り込む**
                タグをタップすると、そのタグの商品だけを表示します。「すべて」で解除し、「タグなし」で未分類の商品を表示します。下のハンドルで行数を調整できます。

                **タグを付ける・管理する**
                商品編集の「タグ」で選びます。複数選択でき、名前を入力して「＋」で追加できます。「タグで絞る」の右にある「編集」から名前の変更や削除ができます。
                """)
        }
        .sheet(isPresented: $showingProductHelp) {
            // 商品の検索・並べ替えと価格を記録する操作を案内する
            HelpTextSheet(title: "商品登録のヘルプ", text: """
                **商品を探す・追加する**
                商品名やメモで検索できます。追加するには「＋」をタップし、商品名を16文字以内で入力して保存します。

                **指定順で並べ替える**
                「指定順」を選び、「商品一覧」の右にある「並べ替え」をタップします。行の右端のハンドルを上下にドラッグし、「完了」をタップします。絞り込み中は表示中の商品だけを並べ替えられます。

                **価格を記録・比較する**
                商品をタップして「価格の推移」を開き、「今日の価格を記録する」を選びます。商品名やタグは商品欄の編集ボタンから変更できます。

                価格は1パッケージ分の税込価格で比較します。価格の入力で容量を入れると、容量で割った値も表示します。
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
        var rowInsets = compactRowInsets
        rowInsets.top = 10
        return VStack(alignment: .leading, spacing: 6) {
            sortControls
            if showsPriceHeader {
                Text("直近の買い値")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    // 見出しには商品行の価格と同じ右余白を使う
                    .padding(.trailing, ProductNamePriceLayout.priceTrailingInset)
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
                     ascending: sortOrder == .manual ? nil : sortAscending, title: { $0.title },
                     minimumButtonHeight: 44) { option in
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
            // 容量は買い値に使う購入記録だけから読み出す
            let purchase = summary?.latestPurchase
            return ProductRow(id: product.id, purchases: summary?.purchases ?? 0,
                              latestDay: summary?.latestDay, price: purchase?.comparablePrice,
                              capacityDetail: purchase?.capacityBreakdown)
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

        let manuallyOrdered = products.sorted(by: manualPrecedes)
        do {
            // 失敗した場合は、この並べ替えだけを取り消す
            try context.performCatalogMutation([]) { mutation in
                // 絞り込み中は表示中の商品の位置だけを入れ替える
                for (index, product) in manuallyOrdered.enumerated() {
                    let item = visibleIDs.contains(product.id) ? replacement.next() ?? product : product
                    if item.manualOrder != index {
                        mutation.preserve(item, \.manualOrder)
                        item.manualOrder = index
                    }
                }
            }
            // ドラッグ後の順序を保存できたら、一時的な先頭表示を解除する
            newlyAddedProductIDs.removeAll()
            catalogRows = sortedRows(catalogRows, products: products)
            reorderError = false
        } catch {
            reorderError = true
        }
    }

    @ViewBuilder
    private func productButton(_ product: Product, price: Decimal?, capacityDetail: String? = nil,
                               isReordering: Bool = false) -> some View {
        let memo = product.memo.flatMap { $0.isEmpty ? nil : $0 }
        let visibleCapacity = isReordering ? nil : capacityDetail
        // アーカイブには買い値欄を設けない
        let spokenPrice = product.archived ? nil : (price.map(yen) ?? String(localized: "購入履歴なし"))
        let content = VStack(alignment: .leading, spacing: 2) {
            if isReordering {
                Text(product.name).font(.headline).oneLineName()
            } else {
                // 縮めても商品名が収まらない文字サイズでは、商品名を1行目、金額を2行目に分ける
                ProductNamePriceLayout {
                    Text(product.name).font(.headline).oneLineName()
                    if !product.archived { catalogPrice(price) }
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        .frame(width: ProductNamePriceLayout.chevronWidth, alignment: .trailing)
                        .foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                // 換算があるときは、行の高さを確保したまま商品名と価格を少し下に寄せる
                .padding(.bottom, visibleCapacity == nil ? 0 : 4)
                .frame(minHeight: 44, alignment: visibleCapacity == nil ? .center : .bottom)
            }
            if memo != nil || visibleCapacity != nil {
                // 容量換算はメモと同じ行の右端に置き、買い値の表示幅とは分ける
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let memo {
                        Text(memo).font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let visibleCapacity {
                        CapacityPriceCaption(text: visibleCapacity)
                            .layoutPriority(1)
                            .padding(.trailing, ProductNamePriceLayout.priceTrailingInset)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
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
            .accessibilityValue(Text(verbatim: [spokenPrice, memo, visibleCapacity]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "、")))
        }
    }

    private func catalogPrice(_ price: Decimal?) -> some View {
        // 購入前の商品は金額の代わりに状態を小さく表示する
        Group {
            if let price {
                yenText(price).font(.headline).monospacedDigit().foregroundStyle(.primary)
            } else {
                Text("購入履歴なし").font(.caption).foregroundStyle(.secondary)
            }
        }
            .lineLimit(1).minimumScaleFactor(0.75)
            .padding(.leading, 8)
            .padding(.trailing, ProductNamePriceLayout.priceInset)
            .frame(minWidth: 100, alignment: .trailing)
            .layoutPriority(1)
    }

    private var tagsForNewProduct: [String] {
        guard case .tag(let key) = tagFilter else { return [] }
        return availableTags.filter { searchKey($0) == key }
    }

    private func addProduct() {
        // 商品の入力を始める前に、表示中の登録枠を確認する
        searchFocused = false
        do {
            try CatalogRegistrationKind.product.requireSlot(in: context, plan: recordPlans.plan)
            editorRequest = CatalogEditRequest(name: clean(search))
        } catch let limit as CatalogRegistrationLimit {
            productAdditionLimit = limit
        } catch {
            showingProductCountError = true
        }
    }

    private func beginPurchaseRecord(for product: Product) {
        // 上限への対応が済むまで、価格入力のある画面へ遷移しない
        recordPlans.requestRecordStart(for: product, in: context, onReady: {
            path.append(Page.recordPurchase(product.id))
        }, onFailure: {
            showingRecordCountError = true
        })
    }

    private func showNewProductFirst(_ product: Product) {
        // 検索を解除すると、追加された商品と既存の商品を同じ一覧で確認できる
        search = ""
        if sortOrder != .manual {
            newlyAddedProductIDs.append(product.id)
            catalogRows = sortedRows(catalogRows, products: products)
        }
    }

    private func purchaseEditor(for product: Product) -> some View {
        // 買い値の記録でも、商品ごとに最後に選んだ店舗と税率を引き継ぐ
        let productID = product.id
        let history = (try? context.fetch(FetchDescriptor<PriceRecord>(
            predicate: #Predicate { $0.productID == productID }))) ?? []
        let priorStore = product.preferredStore(in: stores, history: history)
        let priorRate = product.priceTaxRate == nil
            ? history.filter { !$0.isDirect }.sorted { ($1.day, $1.createdAt) < ($0.day, $0.createdAt) }
                .lazy.compactMap { $0.input?.rate }.first : nil
        return PriceEditor(product: product, priorStore: priorStore, priorRate: priorRate,
                           priorCapacity: PriceRecord.latestPurchasedCapacity(in: history),
                           recordsPurchase: true) { EmptyView() }
    }
}

// 各画面で見出しのヘルプボタンの外観をそろえる
func panelHelpButton(_ label: LocalizedStringKey, largeTarget: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: "questionmark.circle")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            // 設定では隣の操作に触れにくいようヘルプ専用の幅を確保する
            .frame(width: largeTarget ? 44 : 36, height: largeTarget ? 44 : 32, alignment: largeTarget ? .center : .leading)
            .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(Text(label))
}

struct ProductEditor: View {
    @Environment(\.colorScheme) private var colorScheme
    // 楽天での商品名取得を再開するまで、バーコード検索を非表示にする
    private static let barcodeLookupEnabled = false
    private static let nameLimit = 16
    private static let memoLimit = 200
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(RecordPlanStore.self) private var recordPlans
    @Query private var products: [Product]
    @Query(sort: \ProductTag.name) private var registeredTags: [ProductTag]
    private let product: Product?
    private let initialName: String
    // 画面遷移で開いた場合は親のナビゲーションを使う
    private let isPushed: Bool
    private let onDelete: (() -> Void)?
    private let onSave: (Product) -> Void
    @State private var name: String
    @State private var memo: String
    @State private var memoInputLimit: Int
    @State private var tags: [String]
    @State private var newTagNames: [String] = []
    @State private var availableTagNames: [String] = []
    @State private var initialTags: [String]
    @State private var tagSearch = ""
    @State private var showingBarcodeScanner = false
    @State private var usedOpenFoodFactsLookup = false
    @FocusState private var nameFocused: Bool
    @FocusState private var tagSearchFocused: Bool
    @State private var showingTagAddition = false
    @State private var archived: Bool
    @State private var showingArchiveHelp = false
    @State private var showingTagHelp = false
    @State private var showingTagManagement = false
    @State private var confirmingProductDeletion = false
    @State private var registrationLimit: CatalogRegistrationLimit?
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
        let initialMemo = product?.memo ?? ""
        _memo = State(initialValue: initialMemo)
        // 全文を追記して保存したメモも、再編集時に欠けないようにする
        _memoInputLimit = State(initialValue: max(Self.memoLimit, initialMemo.count))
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
        // 入力欄と同じ上限を使い、前後の空白だけを除く
        clean(String(memo.prefix(memoInputLimit)))
    }

    private var hasDuplicateName: Bool {
        // アーカイブも照合し、編集中の商品名をそのまま使う場合は許可する
        let key = searchKey(name)
        guard !key.isEmpty, product.map({ searchKey($0.name) }) != key else { return false }
        return products.contains { searchKey($0.name) == key }
    }

    private var canSave: Bool {
        (1...Self.nameLimit).contains(clean(name).count) && !hasDuplicateName
    }

    private var tagHelpText: LocalizedStringResource {
        """
        **既存のタグを付ける**
        タグ名をタップすると選択でき、もう一度タップすると外せます。一つの商品に複数のタグを付けられます。選び終えたら商品編集画面の「保存」をタップします。

        **新しいタグを登録して付ける**
        「タグ名で検索」の右にある「＋」をタップし、16文字以内のタグ名を入力して保存します。追加したタグは選択済みになるので、商品編集画面の「保存」をタップして登録と割り当てを確定します。
        """
    }

    private var archiveHelpText: LocalizedStringResource {
        """
        **アーカイブとは**
        しばらく買わない商品を通常の商品欄から外し、表示中の枠を空けられます。商品名やタグで引き続き探すことができ、価格履歴は「アーカイブ（非表示）」から商品を開いて確認できます。

        **検索候補に戻すには**
        「アーカイブ（非表示）」から商品を開き、「アーカイブ（非表示にする）」をオフにして保存してください。上限に達している場合は、表示中の別の商品を先にアーカイブしてください。
        """
    }

    var body: some View {
        Group {
            if isPushed {
                editorForm
                    .sheet(isPresented: $showingTagHelp) { HelpTextSheet(title: "タグ登録のヘルプ", text: tagHelpText) }
                    .sheet(isPresented: $showingArchiveHelp) { HelpTextSheet(title: "アーカイブのヘルプ", text: archiveHelpText) }
            } else {
                // 商品の追加・編集シートでは入力内容を保ったままヘルプに進む
                NavigationStack {
                    editorForm
                        .navigationDestination(isPresented: $showingTagHelp) {
                            HelpTextPage(title: "タグ登録のヘルプ", text: tagHelpText)
                        }
                        .navigationDestination(isPresented: $showingArchiveHelp) {
                            HelpTextPage(title: "アーカイブのヘルプ", text: archiveHelpText)
                        }
                }
            }
        }
        .task {
            // 追加画面の名前欄が表示されてからフォーカスする
            guard product == nil else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            nameFocused = true
        }
        .onAppear(perform: refreshTagChoices)
        .onChange(of: newTagNames) { refreshTagChoices() }
        .sheet(isPresented: $showingBarcodeScanner) {
            ProductBarcodeScanner(onFound: applyBarcodeName)
        }
        .onReceive(NotificationCenter.default.publisher(for: CatalogChanges.didSave, object: context).receive(on: RunLoop.main)) { notification in
            if !CatalogChanges.inNotification(notification).intersection([.products, .tags]).isEmpty { refreshTagChoices() }
        }
        .sheet(isPresented: $showingTagManagement) {
            TagManagementSheet(draftNames: $newTagNames) { edit in
                // シートで変更したマスターと、保存前の選択状態を揃える
                tags = edit.applying(to: tags)
                initialTags = edit.applying(to: initialTags)
            }
        }
        .sheet(isPresented: $showingTagAddition) {
            TagAdditionSheet(name: clean(tagSearch), existingNames: availableTagNames + newTagNames + tags) { name in
                // 新しいタグは選択済みにし、商品を保存するときに登録する
                newTagNames.append(name)
                tags.append(name)
                tagSearch = ""
            }
        }
    }

    private var editorForm: some View {
        // 枠と説明で同じ照合結果を使う
        let duplicate = hasDuplicateName
        return Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    // 入力欄を淡い背景で区切り、空欄には項目名を表示する
                    OneLineNameField(title: "商品名", text: $name, prompt: Text("商品名").foregroundColor(.secondary),
                                     isFocused: nameFocused, hasError: duplicate || Self.nameLimit < clean(name).count)
                        .focused($nameFocused)
                        .submitLabel(product == nil ? .done : .return)
                        .onSubmit {
                            guard product == nil else { return }
                            // 保存できない名前なら、完了キーの処理後に名前欄へ戻す
                            guard canSave else {
                                DispatchQueue.main.async { nameFocused = true }
                                return
                            }
                            save()
                        }
                    if duplicate {
                        Text("既に登録されています").font(.caption).foregroundStyle(.red)
                    } else if Self.nameLimit < clean(name).count {
                        Text("商品名は16文字以内で入力してください").font(.caption).foregroundStyle(.red)
                    }
                    MemoField(text: $memo, limit: memoInputLimit)
                }
            } header: {
                HStack {
                    CatalogHeading("商品")
                    Spacer()
                    if Self.barcodeLookupEnabled, product == nil {
                        Button {
                            nameFocused = false
                            tagSearchFocused = false
                            showingBarcodeScanner = true
                        } label: {
                            Label("バーコード読み取り", systemImage: "barcode.viewfinder")
                        }
                        .buttonStyle(.borderless)
                        .font(.footnote)
                    }
                }
            } footer: {
                // 自動入力した名称の出典を表示する
                if usedOpenFoodFactsLookup, let url = URL(string: "https://world.openfoodfacts.org/") {
                    Link("商品名の出典：Open Food Facts", destination: url)
                }
            }
            tagSection
            if product != nil {
                Section {
                    // 上限の確認には既存のアーカイブ用バインディングを使う
                    CatalogArchiveRow(archived: archiveSelection) { showingArchiveHelp = true }
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            if product?.archived == true, archived {
                // 保存済みのアーカイブがオンのときだけ削除できる
                Section {
                    CatalogDeleteButton(title: "この商品を削除する") { confirmingProductDeletion = true }
                }
            }
        }
        // 名前やメモからタグ選択へ移るときにキーボードを下げられるようにする
        .scrollDismissesKeyboard(.interactively)
        .listSectionSpacing(.custom(12))
        .confirmationDialog("この商品を削除しますか？", isPresented: $confirmingProductDeletion,
                            titleVisibility: .visible) {
            Button("削除する", role: .destructive, action: deleteProduct)
            Button("キャンセル", role: .cancel) {}
        } message: {
            if let product {
                Text("「\(product.name)」と、その商品のすべての記録が削除されます。この操作は取り消せません。")
            }
        }
        .catalogLimitAlert(product == nil ? "商品登録の上限" : "アーカイブを解除できません",
                           limit: $registrationLimit, forUnarchiving: product != nil)
        .sokoneListBackground()
        // 登録済みの商品を開いたときだけタイトルに編集アイコンを付ける
        .modifier(EditorNavigation(title: product == nil ? "商品追加" : "商品編集",
                                   titleIcon: product == nil ? nil : "square.and.pencil",
                                   hasChanges: hasChanges, showsCloseButton: !isPushed,
                                   canSave: canSave,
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
        let selected = Set(tags.map(searchKey))
        let known = availableTagNames
        // タグ候補も商品・店舗と同じ表記ゆれを吸収する
        let query = CatalogSearchQuery(candidate)
        let visibleTags = known.filter { query.matches($0) }
        let atLimit = ProductTagLimit.maximum <= known.count
        return Section {
            CatalogSearchBar(text: $tagSearch, focused: $tagSearchFocused,
                             searchLabel: "タグ名で検索", addLabel: "タグを追加") {
                tagSearchFocused = false
                showingTagAddition = true
            }
            .listRowBackground(SokonePalette(colorScheme: colorScheme).skyBackground)
            if !visibleTags.isEmpty {
                // 折り返しても利用件数順を保ち、同じ位置で選択と解除を切り替える
                AZFlowLayout(spacing: CompactCatalogSpacing.horizontal, rowSpacing: CompactCatalogSpacing.vertical,
                             alignment: .leading) {
                    ForEach(visibleTags, id: \.self) { tag in
                        let key = searchKey(tag)
                        CatalogCapsule(title: tag, selected: selected.contains(key),
                                       minHeight: CompactCatalogSpacing.minimumHeight, style: .lemon, showsCheck: true) {
                            if selected.contains(key) {
                                tags.removeAll { searchKey($0) == key }
                            } else {
                                tags.append(tag)
                                tagSearch = ""
                            }
                        }
                    }
                }
                .listRowBackground(SokonePalette(colorScheme: colorScheme).tagBackground)
            } else if !candidate.isEmpty && !atLimit {
                // 検索結果がない場合も、入力した名前で追加できることを伝える
                Text("追加ボタンをタップすれば追加できます")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            HStack(spacing: 7) {
                CatalogHeading("タグ")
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
                    try CatalogRegistrationKind.product.requireSlot(in: context, plan: recordPlans.plan)
                } catch let limit as CatalogRegistrationLimit {
                    registrationLimit = limit
                    return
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
            let productID = product.id
            try context.deleteProduct(product)
            recordPlans.forgetProduct(productID)
            if let onDelete { onDelete() } else { dismiss() }
        } catch {
            self.error = "商品を削除できませんでした"
        }
    }

    private func applyBarcodeName(_ productName: String) {
        name = clean(String(productName.prefix(Self.nameLimit)))
        usedOpenFoodFactsLookup = true

        // 収まらない名前は既存のメモの下に追記し、同じ名称は重ねない
        guard Self.nameLimit < productName.count,
              !memo.split(whereSeparator: \.isNewline).contains(where: { $0 == productName }) else { return }
        let updatedMemo = memo.isEmpty ? productName : memo + "\n" + productName

        // 自動入力で上限を超える場合も、メモと商品名の全文を残す
        memoInputLimit = max(memoInputLimit, updatedMemo.count)
        memo = updatedMemo
    }

    private func save() {
        guard canSave else { return }
        // 商品編集の保存では、登録済みの容量や定価を上書きしない
        let item = product ?? Product(name: clean(name))
        // 旧データの割り当てを外すときも、タグ名をマスターに移して残す
        let registeredKeys = Set(registeredTags.map(\.key))
        let namesToKeep = catalogTags([], including: item.tags + tags + newTagNames).map(\.name)
        do {
            // 新規登録とアーカイブ解除のときだけ、保存直前にも空き枠を確認する
            if !archived, product == nil || product?.archived == true {
                try CatalogRegistrationKind.product.requireSlot(in: context, plan: recordPlans.plan)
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
            let savedMemo = memoToSave
            // 失敗した場合は、この保存で加えた変更だけを取り消す
            try context.performCatalogMutation(changes) { mutation in
                if product != nil {
                    // 画面が参照している商品にも、失敗時は元の値を書き戻す
                    mutation.preserve(item, \.name)
                    mutation.preserve(item, \.memo)
                    mutation.preserve(item, \.tagNames)
                    mutation.preserve(item, \.archived)
                }
                for name in newMasters {
                    context.insert(ProductTag(name: name))
                }
                item.name = clean(name)
                item.memo = savedMemo.isEmpty ? nil : savedMemo
                item.tags = tags
                item.archived = archived
                if product == nil {
                    try insertAtStartOfManualOrder(item, mutation: &mutation)
                }
            }
            onSave(item)
            dismiss()
        } catch let limit as CatalogRegistrationLimit {
            if product != nil { archived = true }
            registrationLimit = limit
        } catch {
            self.error = "商品を保存できませんでした"
        }
    }

    private func insertAtStartOfManualOrder(_ item: Product, mutation: inout CatalogMutation) throws {
        let existing = try context.fetch(FetchDescriptor<Product>())
        let firstOrder = existing.compactMap(\.manualOrder).min() ?? 0

        // 保存済みの順序値の手前に採番し、値を引けない場合だけ既存の並びを振り直す
        if firstOrder == Int.min {
            for (index, product) in existing.sorted(by: manualPrecedes).enumerated() {
                mutation.preserve(product, \.manualOrder)
                product.manualOrder = index
            }
            item.manualOrder = -1
        } else {
            item.manualOrder = firstOrder - 1
        }
        context.insert(item)
    }
}

// 商品・店舗・タグの検索欄で、空欄からでも追加画面を開けるようにする
struct CatalogSearchBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    let searchLabel: LocalizedStringKey
    let addLabel: LocalizedStringKey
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
                    .font(.largeTitle)
                    .foregroundStyle(colors.skyText)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
        }
    }

    private var searchField: some View {
        let currentID = fieldID
        let query = Binding(get: { text }, set: { value in
            // クリア前の入力欄から遅れて届いた変換結果は反映しない
            if currentID == fieldID { text = value }
        })
        return TextField(searchLabel, text: query,
                         prompt: Text(searchLabel).font(.system(size: min(promptSize, 19))).foregroundColor(.secondary))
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
    private static let memoLimit = 200
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(RecordPlanStore.self) private var recordPlans
    @Query private var stores: [Store]
    private let store: Store?
    private let onSave: (Store) -> Void
    @State private var name: String
    @State private var address: String
    @State private var phone: String
    @State private var memo: String
    @State private var archived: Bool
    @State private var error: String?
    @State private var showingArchiveHelp = false
    @State private var confirmingStoreDeletion = false
    @State private var registrationLimit: CatalogRegistrationLimit?
    @FocusState private var focusedField: Field?

    private var hasDuplicateName: Bool {
        // アーカイブと固定候補の「未選択」も既存名に含める
        let key = searchKey(name)
        guard !key.isEmpty, store.map({ searchKey($0.name) }) != key else { return false }
        return key == searchKey(Store.unknownName) || stores.contains { searchKey($0.name) == key }
    }

    private var canSave: Bool {
        (1...16).contains(clean(name).count) && !hasDuplicateName
    }

    init(store: Store? = nil, name: String = "", onSave: @escaping (Store) -> Void = { _ in }) {
        self.store = store
        self.onSave = onSave
        _name = State(initialValue: store?.name ?? name)
        _address = State(initialValue: store?.address ?? "")
        _phone = State(initialValue: store?.phone ?? "")
        _memo = State(initialValue: store?.memo ?? "")
        _archived = State(initialValue: store?.archived ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            storeInfo
            if store != nil {
                // ヘルプを開く前に店舗情報の入力を終える
                CatalogArchiveRow(archived: archiveSelection) {
                    focusedField = nil
                    showingArchiveHelp = true
                }
                .padding(.horizontal, 16)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            }
            if let error { Text(error).foregroundStyle(.red) }
            if let store, store.archived, archived {
                // 保存済みのアーカイブがオンのときだけ、末尾に削除操作を出す
                CatalogDeleteButton(title: "この店舗を削除する") {
                    focusedField = nil
                    confirmingStoreDeletion = true
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                .confirmationDialog("この店舗を削除しますか？", isPresented: $confirmingStoreDeletion,
                                    titleVisibility: .visible) {
                    Button("削除する", role: .destructive, action: deleteStore)
                    Button("キャンセル", role: .cancel) {}
                } message: {
                    Text("「\(store.name)」と、その店舗のすべての記録が削除されます。この操作は取り消せません。")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .task {
            // 店舗の追加画面に遷移したら名前欄を開く
            guard store == nil else { return }
            await Task.yield()
            guard !Task.isCancelled, focusedField == nil else { return }
            focusedField = .name
        }
        .navigationDestination(isPresented: $showingArchiveHelp) {
            // 店舗の編集中の内容を保持し、同じシート内で説明を開く
            HelpTextPage(title: "アーカイブのヘルプ",
                         text: "アーカイブすると新しい記録の店舗候補から外れます。保存済みの記録には店舗名が残ります。候補に戻すには、アーカイブをオフにして保存します。")
        }
        .catalogLimitAlert(store == nil ? "店舗登録の上限" : "アーカイブを解除できません",
                           limit: $registrationLimit, forUnarchiving: store != nil)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save).disabled(!canSave)
            }
        }
    }

    private var storeInfo: some View {
        let nameLength = clean(name).count
        let duplicate = hasDuplicateName
        return VStack(alignment: .leading, spacing: 8) {
            CatalogHeading("店舗情報").padding(.leading, 16)
            VStack(alignment: .leading, spacing: 0) {
                // 店舗名は商品・タグと同じ入力欄にし、住所と電話番号は任意のままにする
                OneLineNameField(title: "店舗名", text: $name, isFocused: focusedField == .name,
                                 hasError: duplicate || 16 < nameLength)
                    .focused($focusedField, equals: .name)
                    .submitLabel(store == nil ? .done : .return)
                    .onSubmit {
                        guard store == nil else { return }
                        // 空欄や重複などで保存できないときは名前の入力を続ける
                        guard canSave else {
                            DispatchQueue.main.async { focusedField = .name }
                            return
                        }
                        save()
                    }
                    .padding(.vertical, 8)
                if duplicate {
                    Text("既に登録されています")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.bottom, 6)
                } else if 16 < nameLength {
                    Text("16文字以内に短くしてください（\(nameLength)文字）")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.bottom, 6)
                }
                Divider()
                TextField("住所", text: $address).textContentType(.fullStreetAddress)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .phone }
                    .focused($focusedField, equals: .address)
                    .frame(minHeight: 48)
                Divider()
                TextField("電話番号", text: $phone).keyboardType(.phonePad).textContentType(.telephoneNumber)
                    .focused($focusedField, equals: .phone)
                    .frame(minHeight: 48)
                // 店舗の補足情報を登録・編集できるようにする
                Divider()
                MemoField(text: $memo, limit: Self.memoLimit, expandsWithText: true)
            }
            .padding(.horizontal, 16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private var archiveSelection: Binding<Bool> {
        Binding(get: { archived }, set: { newValue in
            // アーカイブ解除に空きがなければ、スイッチをオンのままにする
            if !newValue, store?.archived == true {
                do {
                    try CatalogRegistrationKind.store.requireSlot(in: context, plan: recordPlans.plan)
                } catch let limit as CatalogRegistrationLimit {
                    focusedField = nil
                    registrationLimit = limit
                    return
                } catch {
                    self.error = "表示中の店舗数を確認できませんでした"
                    return
                }
            }
            archived = newValue
        })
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
        // 新規登録とアーカイブ解除は、保存直前にも店舗の空き枠を確認する
        do {
            if !archived, store == nil || store?.archived == true {
                try CatalogRegistrationKind.store.requireSlot(in: context, plan: recordPlans.plan)
            }
        } catch let limit as CatalogRegistrationLimit {
            if store != nil { archived = true }
            registrationLimit = limit
            return
        } catch {
            self.error = "表示中の店舗数を確認できませんでした"
            return
        }
        let item = store ?? Store(name: clean(name))
        // 電話番号やメモだけの変更は店舗一覧の表示や順序に影響しない
        let affectsCatalog = store == nil || item.name != clean(name) || item.address != clean(address) || item.archived != archived
        do {
            // 失敗した場合は、この保存で加えた変更だけを取り消す
            try context.performCatalogMutation(affectsCatalog ? .stores : []) { mutation in
                if store != nil {
                    // 画面が参照している店舗にも、失敗時は元の値を書き戻す
                    mutation.preserve(item, \.name)
                    mutation.preserve(item, \.address)
                    mutation.preserve(item, \.phone)
                    mutation.preserve(item, \.memo)
                    mutation.preserve(item, \.archived)
                }
                item.name = clean(name)
                item.address = clean(address)
                item.phone = clean(phone)
                let note = clean(String(memo.prefix(Self.memoLimit)))
                item.memo = note.isEmpty ? nil : note
                item.archived = archived
                if store == nil { context.insert(item) }
            }
            onSave(item)
            // 追加した店舗は選択コールバックでシートを閉じ、既存の店舗は編集元の一覧へ戻る
            if store != nil { dismiss() }
        } catch {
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
    private enum Page: Hashable {
        case plans
        case tags
        case stores([CatalogChoice])
    }

    let onTagEdit: (ProductTagEdit) -> Void

    @AppStorage(AppearanceMode.storageKey) private var appearanceMode = AppearanceMode.system
    @State private var choosingAppearance = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(RecordPlanStore.self) private var plans
    #if DEBUG
    @AppStorage(RecordListBatch.Size.debugPreferenceKey) private var recordListPageSize: RecordListBatch.Size = .standard
    #endif
    @State private var locationAuthorization: CLAuthorizationStatus = .notDetermined
    @State private var cameraAuthorization: AVAuthorizationStatus = .notDetermined
    @State private var showingBackupHelp = false
    @State private var path = NavigationPath()
    @State private var showingStoreLoadError = false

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

    // 撮影時と同じカメラ権限の現在値を表示する
    private var cameraAuthorizationNote: LocalizedStringKey {
        switch cameraAuthorization {
        case .notDetermined: "現在の許可：確認が必要"
        case .restricted: "現在の許可：制限あり"
        case .denied: "現在の許可：なし"
        case .authorized: "現在の許可：許可済み"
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
        NavigationStack(path: $path) {
            Form {
                Section {
                    // 利用プランと購入の復元を設定の先頭に置く
                    NavigationLink(value: Page.plans) {
                        // 狭い画面ではプラン名を次の行に送る
                        AZAdaptiveControlRow {
                            SettingsRowLabel(title: "利用プラン・購入の復元", systemImage: "star.fill")
                        } control: {
                            CurrentPlanBadge(plan: plans.plan)
                        }
                    }
                    .accessibilityLabel("利用プラン・購入の復元")
                    .accessibilityValue(Text(plans.plan.title))
                } header: {
                    CatalogHeading("プランと購入")
                }
                Section {
                    // 編集一覧は設定と同じシート内で開く
                    NavigationLink(value: Page.tags) {
                        SettingsRowLabel(title: "タグ編集", systemImage: "tag")
                    }
                    Button(action: openStoreManagement) {
                        forwardRow("店舗編集", systemImage: "storefront")
                    }
                } header: {
                    CatalogHeading("データ管理")
                }
                Section {
                    AZAdaptiveControlRow {
                        SettingsRowLabel(title: "外観モード", systemImage: "circle.lefthalf.filled")
                    } control: {
                        AZDropdownPicker(options: AppearanceMode.allCases, selection: $appearanceMode,
                                         isExpanded: $choosingAppearance, minWidth: 110) { mode in
                            Text(mode.title)
                        }
                    }
                } header: {
                    CatalogHeading("表示")
                } footer: {
                    Text("「自動」は端末のライト・ダークの設定に合わせて切り替わります")
                }
                Section {
                    Button(action: openAppSettings) {
                        forwardRow("位置情報の許可", systemImage: "location",
                                   note: locationAuthorizationNote, detail: "店舗の自動選択に使用します")
                    }
                    .accessibilityHint("iOSのアプリ設定を開きます")
                    Button(action: manageCameraAuthorization) {
                        forwardRow("カメラの許可", systemImage: "camera",
                                   note: cameraAuthorizationNote, detail: "記録に添付する写真の撮影に使用します")
                    }
                } header: {
                    CatalogHeading("アクセス許可")
                }
                Section {
                    if plans.plan == .plus { AutomaticBackupRow() }
                    BackupExportRow()
                    BackupImportRow()
                } header: {
                    HStack(spacing: 7) {
                        CatalogHeading("バックアップ")
                        panelHelpButton("バックアップのヘルプ", largeTarget: true) { showingBackupHelp = true }
                    }
                }
                Section {
                    GuideRow()
                    ReviewRow()
                } header: {
                    CatalogHeading("アプリについて")
                } footer: {
                    if let versionLine {
                        Text(versionLine)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 16)
                    }
                }
                #if DEBUG
                // StoreKitの購入手続きをせずに、各プランの動作を試せるようにする
                Section {
                    Picker("利用プラン", selection: Binding(get: { plans.debugPlan }, set: { plans.debugPlan = $0 })) {
                        Text("実際のプラン").tag(nil as RecordPlan?)
                        Text(RecordPlan.free.title).tag(RecordPlan.free as RecordPlan?)
                        Text(RecordPlan.advertising.title).tag(RecordPlan.advertising as RecordPlan?)
                        Text(RecordPlan.plus.title).tag(RecordPlan.plus as RecordPlan?)
                    }
                    // 商品別の記録一覧を、少ない記録でも追加表示できるようにする
                    Picker("記録一覧の1ページの件数", selection: $recordListPageSize) {
                        ForEach([RecordListBatch.Size.compact, .standard], id: \.self) { size in
                            Text("\(size.rawValue)件").tag(size)
                        }
                    }
                } header: {
                    CatalogHeading("デバッグ")
                }
                #endif
            }
            .sokoneListBackground()
            // 商品編集と同じ間隔で関連する操作をまとめる
            .listSectionSpacing(.custom(12))
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Page.self) { page in
                // 編集一覧とその詳細を同じナビゲーション履歴に積む
                switch page {
                case .plans:
                    RecordPlanSettings()
                case .tags:
                    TagManagementSheet(draftNames: .constant([]), isPushed: true, onEdit: onTagEdit)
                case .stores(let choices):
                    storeManagementPage(choices: choices)
                }
            }
            .alert("店舗一覧を読み込めませんでした", isPresented: $showingStoreLoadError) {
                Button("OK", role: .cancel) {}
            }
            .navigationDestination(isPresented: $showingBackupHelp) {
                // 設定と同じシートで、圧縮と復元の手順を案内する
                HelpTextPage(title: "バックアップのヘルプ", text: """
                    **バックアップと圧縮**
                    「記録を圧縮する」をオンにして書き出すと、すべての記録のバックアップが成功したあとに、端末の古い記録を整理します。残す件数はスイッチの下に表示されます。

                    **圧縮前の記録を戻す**
                    「バックアップを読み込む」で圧縮前のファイルを選ぶと、圧縮で削除した記録を復元できます。同じ記録はファイルの内容で上書きされ、書き出し後に追加した記録は残ります。

                    **iCloud Driveに自動バックアップ**
                    プレミアムでオンにすると、アプリの使用中に変更があるデータを1日1回まで書き出し、端末ごとに最新\(AutomaticBackup.generationCount)世代を残します。保存先はiCloud Driveの「底値メモ／Sokone_Automatic_Backups」です。「保存先を変更」で別のフォルダを選ぶと、その中に「Sokone_Automatic_Backups」を作って保存します。復元するときは「バックアップを読み込む」の「自動バックアップ」から日時を選びます。別のフォルダに保存したものは「iCloud Driveなどから選ぶ」で選びます。
                    """)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                // シートを開いた時と、iOSの設定から戻った時に許可状態を読み直す
                if phase == .active {
                    locationAuthorization = CLLocationManager().authorizationStatus
                    cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly) }
                }
            }
        }
    }

    private func forwardRow(_ title: LocalizedStringKey, systemImage: String,
                            note: LocalizedStringKey? = nil, detail: LocalizedStringKey? = nil) -> some View {
        HStack(spacing: 8) {
            SettingsRowLabel(title: title, systemImage: systemImage, note: note, detail: detail)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private func manageCameraAuthorization() {
        // 初回は許可を尋ね、以降はiOSのアプリ設定で変更する
        guard AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined else {
            openAppSettings()
            return
        }
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
        }
    }

    private func openStoreManagement() {
        // 表示前に一覧を取得し、初回から店舗を表示する
        do {
            path.append(Page.stores(try context.fetchCatalogStoreChoices()))
        } catch {
            showingStoreLoadError = true
        }
    }

    private func storeManagementPage(choices: [CatalogChoice]) -> some View {
        CatalogPicker(title: "店舗", choices: choices, reloadChoices: { try? context.fetchCatalogStoreChoices() },
                      isManagingInParent: true, onSelect: { _ in }, checkAddition: {
            try CatalogRegistrationKind.store.requireSlot(in: context, plan: plans.plan)
        }) { request in
            if let choice = request.choice, let store = try? context.fetchCatalogStore(id: choice.id) {
                StoreEditor(store: store)
            } else {
                Text("店舗が見つかりません").foregroundStyle(.secondary)
            }
        }
    }
}

/// 設定画面の操作行。アイコン・太字の見出し・補足を並べる
/// 商品一覧の行で、商品名・金額・矢印を並べる。
/// 商品名を最小まで縮めても1行に入らないときだけ、金額を2行目の右端へ送る
private struct ProductNamePriceLayout: Layout {
    private static let columnSpacing: CGFloat = 8
    static let chevronWidth: CGFloat = 12
    static let priceInset: CGFloat = 2
    // 矢印側の余白を詰め、価格と換算の右端を同じ位置に揃える
    static let priceTrailingInset = chevronWidth + columnSpacing + priceInset
    private let spacing = ProductNamePriceLayout.columnSpacing
    // 商品名の oneLineName() と同じ縮小率
    private let minimumNameScale: CGFloat = 0.5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width }
            + spacing * CGFloat(max(0, subviews.count - 1))
        let frames = frames(in: width, subviews: subviews)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(in: bounds.width, subviews: subviews)
        let height = frames.map(\.maxY).max() ?? 0
        let originY = bounds.minY + (bounds.height - height) / 2
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: originY + frame.minY),
                          proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    private func frames(in width: CGFloat, subviews: Subviews) -> [CGRect] {
        guard let name = subviews.first, let chevron = subviews.last, subviews.count > 1 else {
            return subviews.map { CGRect(origin: .zero, size: $0.sizeThatFits(ProposedViewSize(width: width, height: nil))) }
        }
        let price = subviews.count > 2 ? subviews[1] : nil
        let chevronSize = chevron.sizeThatFits(.unspecified)
        let priceSize = price?.sizeThatFits(.unspecified) ?? .zero
        let trailingWidth = chevronSize.width + (price == nil ? 0 : priceSize.width + spacing)
        let nameWidth = max(0, width - trailingWidth - spacing)
        let nameIdeal = name.sizeThatFits(.unspecified).width
        let nameSize = name.sizeThatFits(ProposedViewSize(width: nameWidth, height: nil))

        if price == nil || nameIdeal * minimumNameScale <= nameWidth {
            // 1行：商品名は残りの幅で縮め、金額と矢印を右端に置く
            let height = max(nameSize.height, priceSize.height, chevronSize.height)
            var frames = [CGRect(x: 0, y: (height - nameSize.height) / 2, width: nameWidth, height: nameSize.height)]
            if price != nil {
                frames.append(CGRect(x: width - trailingWidth, y: (height - priceSize.height) / 2,
                                     width: priceSize.width, height: priceSize.height))
            }
            frames.append(CGRect(x: width - chevronSize.width, y: (height - chevronSize.height) / 2,
                                 width: chevronSize.width, height: chevronSize.height))
            return frames
        }

        // 2行：商品名を1行目の幅いっぱいに置き、金額は2行目の右端、矢印は2行の中央に置く
        let wideNameWidth = max(0, width - chevronSize.width - spacing)
        let wideName = name.sizeThatFits(ProposedViewSize(width: wideNameWidth, height: nil))
        let height = wideName.height + priceSize.height
        let priceX = max(0, width - chevronSize.width - spacing - priceSize.width)
        return [
            CGRect(x: 0, y: 0, width: wideNameWidth, height: wideName.height),
            CGRect(x: priceX, y: wideName.height, width: min(priceSize.width, wideNameWidth), height: priceSize.height),
            CGRect(x: width - chevronSize.width, y: (height - chevronSize.height) / 2,
                   width: chevronSize.width, height: chevronSize.height),
        ]
    }
}

private struct SettingsRowLabel: View {
    let title: LocalizedStringKey
    let systemImage: String
    var note: LocalizedStringKey?
    var detail: LocalizedStringKey?
    var busy = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        // 設定はアイコンの位置を揃え、操作名と補足を文字の太さで区別する
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(colors.skyText)
                .frame(width: 36, height: 36)
                .background(colors.skyBackground, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                if let note { Text(note).font(.footnote).foregroundStyle(Color.secondary) }
                if let detail { Text(detail).font(.footnote).foregroundStyle(Color.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            if busy { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: バックアップ

private struct AutomaticBackupRow: View {
    @Environment(AutomaticBackup.self) private var backup
    @Environment(\.colorScheme) private var colorScheme
    @Environment(RecordPlanStore.self) private var plans
    @State private var choosingFolder = false
    @State private var folderPickerFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { backup.isEnabled }, set: { enabled in
                // 保存先を選ばなくても、既定の「底値メモ／Sokone_Automatic_Backups」ですぐに使い始められる
                if enabled { backup.start() } else { backup.stop() }
            })) {
                SettingsRowLabel(title: "iCloud Driveに自動バックアップ", systemImage: "icloud.and.arrow.up",
                                 busy: backup.isSaving)
            }
            Text("アプリの使用中に、変更があれば1日1回まで保存します。最新\(AutomaticBackup.generationCount)世代を残します。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            // 保存先と最後に成功した日時をまとめ、未保存時に成功表示を出さない
            VStack(alignment: .leading, spacing: 6) {
                if backup.bookmark == nil {
                    Text("保存先：iCloud Driveの「底値メモ／Sokone_Automatic_Backups」")
                } else {
                    Text("保存先：\(backup.folderName ?? "")")
                }
                if backup.isEnabled, let date = backup.lastSavedAt {
                    Text("最終書き出し：\(date.formatted(.dateTime.year().month().day().hour().minute()))")
                        .fontWeight(.semibold)
                }
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(SokonePalette(colorScheme: colorScheme).skyBackground, in: RoundedRectangle(cornerRadius: 10))
            if backup.isEnabled {
                if backup.iCloudUnavailable {
                    Text("iCloud Driveを使えません。iOSの設定でiCloudにサインインし、iCloud Driveと「底値メモ」をオンにするか、保存先を変更してください。")
                        .font(.footnote).foregroundStyle(.red)
                } else if backup.failed {
                    Text("自動バックアップを保存できませんでした。保存先を確認してください。")
                        .font(.footnote).foregroundStyle(.red)
                }
                Button { choosingFolder = true } label: {
                    Label("保存先を変更", systemImage: "folder")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                if backup.bookmark != nil {
                    Button { backup.useDefaultFolder() } label: {
                        Text("「底値メモ／Sokone_Automatic_Backups」に戻す")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .disabled(backup.isSaving)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            guard plans.plan == .plus else { return }
            switch result {
            case .success(let folder): Task { await backup.chooseFolder(folder) }
            case .failure: folderPickerFailed = true
            }
        }
        .alert("保存先のフォルダを選べませんでした", isPresented: $folderPickerFailed) {
            Button("OK", role: .cancel) {}
        }
    }
}

// 手動バックアップの保存先と読み込み元を揃える
private let localBackupDirectory = URL.documentsDirectory.appendingPathComponent("Backups", isDirectory: true)

/// 全記録をファイルに保存し、利用者が指定した場合だけ端末側を整理する
struct BackupExportRow: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(RecordPlanStore.self) private var plans
    let overLimit: RecordPlanStore.Offer?

    init(overLimit: RecordPlanStore.Offer? = nil) {
        self.overLimit = overLimit
    }

    @State private var compress = false
    @State private var isPreparing = false
    @State private var choosingBackupDestination = false
    @State private var confirmingCompression = false
    @State private var isPresentingExporter = false
    @State private var export: PreparedExport?
    @State private var notice: Notice?

    private struct PreparedExport {
        let document: BackupDocument
        let backup: SokoneBackup
        let compressionPlan: RecordPlan?
    }

    private struct Notice: Identifiable {
        let id = UUID()
        let title: LocalizedStringKey
        let message: Text
        var closesLimitSheet = false
    }

    private var compressionPlan: RecordPlan? {
        overLimit?.plan ?? (compress ? plans.plan : nil)
    }

    private func canCompress(for plan: RecordPlan) -> Bool {
        // 書き出し中に有効なプランが変わった場合は、別の上限で削除しない
        guard plans.plan == plan,
              plan == .plus || plans.canConfirmFreePlan else { return false }
        return overLimit == nil || plan.recordLimitPerProduct != nil
    }

    private func keepCount(for plan: RecordPlan) -> Int { plan.recordLimitPerProduct ?? 100 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            exportButton
            // 全プランのバックアップセルに同じ圧縮スイッチを置く
            if overLimit == nil {
                Divider()
                compressionControls
            }
        }
        .disabled(isPreparing || export != nil)
    }

    private var compressionControls: some View {
        let plan = plans.plan
        let count = keepCount(for: plan)
        let countLabel: LocalizedStringKey = "圧縮後は商品ごとに最新\(count)件"
        return VStack(alignment: .trailing, spacing: 8) {
            Toggle(isOn: $compress) {
                Text("記録を圧縮する")
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            // 圧縮の対象は端末上の記録だけで、ファイルには全件が入る
            Text(countLabel)
                .font(.footnote.weight(.medium))
                .multilineTextAlignment(.trailing)
                .foregroundStyle(compress ? Color.primary : Color.secondary)
            if compress {
                Label("全件の保存後、端末から古い記録を削除します", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.footnote)
                    .foregroundStyle(Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            }
            if compress && !canCompress(for: plan) {
                Text("購入状況を確認してから圧縮できます。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var exportButton: some View {
        Button {
            if compressionPlan != nil {
                confirmingCompression = true
            } else {
                choosingBackupDestination = true
            }
        } label: {
            if let overLimit, let limit = overLimit.plan.recordLimitPerProduct {
                // 上限シートでは、ほかの選択肢と同じ青文字の行に揃える
                Text(isPreparing ? "書き出し中…" : "バックアップして\(limit)件に圧縮")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            } else {
                SettingsRowLabel(title: isPreparing ? "書き出し中…" : "全ての記録を書き出す（バックアップ）",
                                 systemImage: "square.and.arrow.up",
                                 note: "機種変更のときは、このファイルを新しい端末で読み込みます",
                                 busy: isPreparing)
            }
        }
        // 圧縮は、ファイルの保存に進む前に削除範囲と以後の動作を確認する
        .buttonStyle(.plain)
        .disabled(compressionPlan.map { !canCompress(for: $0) } ?? false)
        // 端末内の保存を選べば、ファイルアプリでフォルダをたどらずに書き出せる
        .confirmationDialog("バックアップの保存先", isPresented: $choosingBackupDestination, titleVisibility: .visible) {
            Button("Backupsに保存") { startExport(keeping: nil) }
            Button("別の保存先を選ぶ") { startExport(keeping: nil, choosingDestination: true) }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(UIDevice.current.userInterfaceIdiom == .pad
                 ? "このiPad内の「底値メモ → Backups」に保存できます。"
                 : "このiPhone内の「底値メモ → Backups」に保存できます。")
        }
        .alert("バックアップ後に記録を圧縮しますか？", isPresented: $confirmingCompression,
               presenting: compressionPlan) { plan in
            Button("Backupsに保存して圧縮", role: .destructive) {
                if canCompress(for: plan) { startExport(keeping: plan) }
            }
            Button("別の保存先を選ぶ") {
                if canCompress(for: plan) { startExport(keeping: plan, choosingDestination: true) }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { plan in
            let count = keepCount(for: plan)
            if let overLimit {
                Text("全記録をファイルに保存してから、「\(overLimit.productName)」の記録だけを新しい順に\(count)件残します。その後は上限に達した商品の記録を追加するたびに、その商品の最も古い1件を削除します。")
            } else {
                Text("保存が完了すると、端末には商品ごとに新しい順に\(count)件を残します。削除する記録もバックアップから読み込めます。")
            }
        }
        .fileExporter(isPresented: $isPresentingExporter, document: export?.document,
                      contentTypes: [.json], defaultFilename: backupFilename(for: export?.backup.exportedAt ?? .now),
                      onCompletion: finishExport, onCancellation: { export = nil })
        // 書き出し画面を「このiPhone内」のバックアップ用フォルダから開く
        .fileDialogDefaultDirectory(localBackupDirectory)
        .alert(item: $notice) { notice in
            Alert(title: Text(notice.title), message: notice.message, dismissButton: .default(Text("OK")) {
                if notice.closesLimitSheet { plans.offer = nil }
            })
        }
    }

    private func backupFilename(for date: Date) -> String {
        let formatter = DateFormatter()
        // ファイル名の日付を端末の言語や暦によらず西暦でそろえる
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return "Sokone_\(formatter.string(from: date))"
    }

    private func startExport(keeping plan: RecordPlan?, choosingDestination: Bool = false) {
        guard !isPreparing, export == nil else { return }
        isPreparing = true
        Task {
            defer { isPreparing = false }
            do {
                // 記録を削除する前に、全データを同じ時点で取得する
                let backup = try SokoneBackup.snapshot(in: modelContext)
                let folder = localBackupDirectory
                let filename = backupFilename(for: backup.exportedAt)
                let (data, savedURL) = try await Task.detached(priority: .userInitiated) { () -> (Data, URL?) in
                    // 圧縮の照合には、写真の参照を補う前のスナップショットを使う
                    let data = try backup.exportData()
                    if choosingDestination { return (data, nil) }

                    // 書き出しを先に完了し、同じ秒のバックアップがあれば別名で残す
                    let files = FileManager.default
                    try files.createDirectory(at: folder, withIntermediateDirectories: true)
                    var url = folder.appendingPathComponent("\(filename).json")
                    if files.fileExists(atPath: url.path) {
                        url = folder.appendingPathComponent("\(filename)_\(UUID().uuidString).json")
                    }
                    try data.write(to: url, options: .atomic)
                    return (data, url)
                }.value
                export = PreparedExport(document: BackupDocument(data: data), backup: backup, compressionPlan: plan)
                if let savedURL {
                    finishExport(.success(savedURL))
                } else {
                    isPresentingExporter = true
                }
            } catch {
                notice = .init(title: "書き出せませんでした", message: Text(verbatim: error.localizedDescription))
            }
        }
    }

    private func finishExport(_ result: Result<URL, Error>) {
        defer { export = nil }
        switch result {
        case .success(let url):
            // ファイル保存と対象プランの確認がそろってから端末側を整理する
            guard let export else { return }
            guard let plan = export.compressionPlan else {
                notice = .init(title: "バックアップを保存しました", message: Text(verbatim: url.lastPathComponent))
                return
            }
            guard canCompress(for: plan) else {
                notice = .init(title: "バックアップを保存しました",
                               message: Text("プランの状態が変わったため、圧縮は行われませんでした。"))
                return
            }
            compress = false
            do {
                let deleted = try export.backup.compressRecords(in: modelContext, keeping: keepCount(for: plan),
                                                                productID: overLimit?.productID)
                if let overLimit {
                    // 圧縮した商品だけ、次の記録で古い記録を入れ替えられるようにする
                    plans.choose(plan, allowingReplacementFor: overLimit.productID)
                    let message: Text = plans.hasPendingRecordStart
                        ? Text("古い記録を\(deleted)件整理しました。続けて新しい記録を入力できます。")
                        : Text("古い記録を\(deleted)件整理しました。記録画面に戻って、もう一度「保存」を押してください。")
                    notice = .init(title: "バックアップと圧縮が完了しました", message: message, closesLimitSheet: true)
                } else {
                    notice = .init(title: "バックアップを保存しました",
                                   message: Text("端末から古い記録を\(deleted)件削除しました。"))
                }
            } catch SokoneBackup.CompressionError.recordsChanged {
                notice = .init(title: "バックアップを保存しました",
                               message: Text("書き出し中に記録が変更されたため、端末の記録は削除していません。もう一度お試しください。"))
            } catch {
                notice = .init(title: "バックアップを保存しました",
                               message: Text("端末の記録を圧縮できませんでした。記録は端末に残っています。"))
            }
        case .failure(let error):
            notice = .init(title: "書き出せませんでした", message: Text(verbatim: error.localizedDescription))
        }
    }
}

private struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        // 完成済みのバックアップをファイルの保存先に渡す
        FileWrapper(regularFileWithContents: data)
    }
}

/// バックアップを読み込む。同じ記録は上書きし、無い記録は追加する
private struct BackupImportRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(RecordPlanStore.self) private var recordPlans
    @Environment(AutomaticBackup.self) private var automaticBackup
    @State private var automaticBackupList = AutomaticBackupList()
    @State private var isRestoring = false
    @State private var localBackupList: LocalBackupList?
    @State private var pendingSelection: BackupSelection?
    @State private var restoreCandidate: RestoreCandidate?
    @State private var deletionAlert: BackupDeletionAlert?
    @State private var isPresentingImporter = false
    @State private var result: ImportResult?

    private enum BackupSelection {
        case file(RestoreCandidate)
        case otherLocation
    }

    // 上書きの確認に、選んだファイルの日時か名前を表示する
    private struct RestoreCandidate {
        let url: URL
        let name: String
    }

    // Observationが生成する拡張から参照できるよう、同じファイル内に公開する
    @Observable
    fileprivate final class LocalBackupList: Identifiable {
        let id = UUID()
        var files: Result<[LocalBackupFile], Error>

        init(files: Result<[LocalBackupFile], Error>) { self.files = files }
    }

    fileprivate struct LocalBackupFile: Identifiable {
        let url: URL
        let modified: Date?
        var id: URL { url }

        // 旧形式のファイル名も画面では新形式で表示する
        var displayName: String {
            url.lastPathComponent.replacingOccurrences(of: "Sokone_Backup_", with: "Sokone_", options: .anchored)
        }
    }

    private enum BackupDeletionAlert: Identifiable {
        case confirm(LocalBackupFile)
        case latest
        case failure(String)

        var id: String {
            switch self {
            case .confirm(let file): file.url.absoluteString
            case .latest: "latest"
            case .failure: "failure"
            }
        }
    }

    private struct ImportResult: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    var body: some View {
        Button(action: showLocalBackups) {
            SettingsRowLabel(title: "バックアップを読み込む", systemImage: "square.and.arrow.down",
                             note: "同じ記録は上書きし、無い記録は追加します", busy: isRestoring)
        }
        .disabled(isRestoring)
        .sheet(item: $localBackupList, onDismiss: openSelectedBackup) { list in
            localBackupPicker(list)
                .opaqueSheetBackground()
        }
        // 保存先がJSONを汎用ファイルとして扱っても選択できるようにし、選択後に形式を検証する
        .fileImporter(isPresented: $isPresentingImporter, allowedContentTypes: [.data],
                      allowsMultipleSelection: false) { selection in
            switch selection {
            case .success(let urls):
                guard let url = urls.first else { return }
                restoreCandidate = RestoreCandidate(url: url, name: url.lastPathComponent)
            case .failure(let error):
                result = .init(title: "読み込めませんでした", message: error.localizedDescription)
            }
        }
        // 今の内容を上書きするため、どこから選んだファイルでも確認してから読み込む
        .alert("このバックアップを読み込みますか？",
               isPresented: Binding(get: { restoreCandidate != nil }, set: { if !$0 { restoreCandidate = nil } }),
               presenting: restoreCandidate) { candidate in
            Button("読み込む") { Task { await restoreBackup(from: candidate.url) } }
            Button("キャンセル", role: .cancel) {}
        } message: { candidate in
            Text("\(candidate.name)\n\n同じ商品・店舗・記録は、バックアップの内容で上書きします。この操作は取り消せません。")
        }
        .alert(item: $result) { result in
            Alert(title: Text(result.title), message: Text(result.message), dismissButton: .default(Text("OK")))
        }
    }

    private var backupTimeFormat: Date.FormatStyle {
        Date.FormatStyle(locale: RecordDay.gregorianLocale(locale), calendar: RecordDay.calendar, timeZone: timeZone)
            .hour().minute().second()
    }

    private func localBackupPicker(_ list: LocalBackupList) -> some View {
        NavigationStack {
            List {
                Section {
                    switch list.files {
                    case .success(let files):
                        if files.isEmpty {
                            Text("保存済みのバックアップはありません").foregroundStyle(.secondary)
                        }
                        ForEach(files) { file in
                            localBackupRow(file, canDelete: file.id != files.first?.id)
                        }
                    case .failure(let error):
                        Text(verbatim: error.localizedDescription).foregroundStyle(.secondary)
                    }
                } header: {
                    CatalogHeading(UIDevice.current.userInterfaceIdiom == .pad
                                 ? "このiPad内 → 底値メモ → Backups" : "このiPhone内 → 底値メモ → Backups")
                }
                // 自動バックアップはプレミアムの機能のため、一覧もプレミアムだけに表示する
                if recordPlans.plan == .plus {
                    Section {
                        automaticBackupRows
                    } header: {
                        CatalogHeading("自動バックアップ（iCloud Drive）")
                    }
                }
                Section {
                    // 端末内と自動保存以外のファイルも同じ画面から選ぶ
                    Button {
                        pendingSelection = .otherLocation
                        localBackupList = nil
                    } label: {
                        SettingsRowLabel(title: "iCloud Driveなどから選ぶ", systemImage: "folder")
                    }
                }
            }
            .sokoneListBackground()
            .task(id: recordPlans.plan) {
                if recordPlans.plan == .plus { await automaticBackupList.observe() }
            }
            .listSectionSpacing(.custom(12))
            .navigationTitle("バックアップを選ぶ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { localBackupList = nil } label: {
                        Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
                    }
                }
            }
            .alert(item: $deletionAlert) { alert in
                switch alert {
                case .confirm(let file):
                    Alert(title: Text("このバックアップを削除しますか？"), message: Text(verbatim: file.displayName),
                          primaryButton: .destructive(Text("削除")) { deleteLocalBackup(file, from: list) },
                          secondaryButton: .cancel(Text("キャンセル")))
                case .latest:
                    Alert(title: Text("最新のバックアップは削除できません"))
                case .failure(let message):
                    Alert(title: Text("バックアップを削除できませんでした"), message: Text(verbatim: message))
                }
            }
        }
    }

    @ViewBuilder
    private var automaticBackupRows: some View {
        switch automaticBackupList.state {
        case .loading:
            ProgressView("自動バックアップを確認中")
        case .unavailable:
            Text("iCloud Driveを使えません。iOSの設定でiCloudにサインインし、iCloud Driveと「底値メモ」をオンにしてください。")
                .foregroundStyle(.secondary)
        case .loaded(let entries):
            if entries.isEmpty {
                Text("自動バックアップはまだありません").foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                Button {
                    pendingSelection = .file(RestoreCandidate(url: entry.url, name: backupDateName(entry.date)))
                    localBackupList = nil
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        backupDateText(entry.date)
                        // 同じiCloudを使う複数の端末のファイルを見分けられるようにする
                        Text(entry.owner == automaticBackup.sourceID ? "この端末で保存" : "別の端末で保存")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func backupDateName(_ date: Date) -> String {
        "\(RecordDateText(date: date).plainText) \(date.formatted(backupTimeFormat))"
    }

    private func backupDateText(_ date: Date) -> some View {
        // 日時が横幅に収まらなければ時刻を次の行に送る
        let colors = SokonePalette(colorScheme: colorScheme)
        let day = RecordDateText(date: date, monthDayFont: .body, secondaryFont: .footnote, monthDayColor: colors.skyText)
        let time = Text(date, format: backupTimeFormat)
            .font(.body.weight(.medium)).monospacedDigit().foregroundStyle(colors.skyText)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                day
                time
            }
            VStack(alignment: .leading, spacing: 2) {
                day
                time
            }
        }
    }

    private func localBackupRow(_ file: LocalBackupFile, canDelete: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                pendingSelection = .file(RestoreCandidate(
                    url: file.url, name: file.modified.map(backupDateName) ?? file.displayName))
                localBackupList = nil
            } label: {
                // 日時とファイル名の領域を読み込みボタンにする
                VStack(alignment: .leading, spacing: 3) {
                    if let modified = file.modified { backupDateText(modified) }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // 保護対象の最新ファイルはグレーのゴミ箱に加えて文字でも示す
                        if !canDelete {
                            Text("最新").font(.caption.weight(.semibold))
                                .foregroundStyle(SokonePalette(colorScheme: colorScheme).buyTimeText)
                                .fixedSize()
                        }
                        Text(verbatim: file.displayName).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            // 最新の1件はゴミ箱をグレーで表示し、削除ボタンを無効にする
            Button {
                deletionAlert = .confirm(file)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(canDelete ? Color.red : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!canDelete)
            .accessibilityLabel("バックアップを削除")
            .accessibilityValue(Text(verbatim: file.displayName))
        }
    }

    private func showLocalBackups() {
        // 取得済みの一覧を渡してからシートを開き、初回も内容を表示する
        localBackupList = LocalBackupList(files: readLocalBackups())
    }

    private func readLocalBackups() -> Result<[LocalBackupFile], Error> {
        Result {
            let files = FileManager.default
            guard files.fileExists(atPath: localBackupDirectory.path) else { return [] }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
            let urls = try files.contentsOfDirectory(at: localBackupDirectory,
                                                     includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            let backups = urls.compactMap { url -> LocalBackupFile? in
                guard url.pathExtension.lowercased() == "json",
                      let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
                return LocalBackupFile(url: url, modified: values.contentModificationDate)
            }
            return backups.sorted {
                ($1.modified ?? .distantPast, $1.url.lastPathComponent) < ($0.modified ?? .distantPast, $0.url.lastPathComponent)
            }
        }
    }

    private func deleteLocalBackup(_ file: LocalBackupFile, from list: LocalBackupList) {
        do {
            // 一覧の表示後にファイルが変わっても、現在の最新ファイルは削除しない
            let files = try readLocalBackups().get()
            list.files = .success(files)
            guard let index = files.firstIndex(where: { $0.id == file.id }) else { return }
            guard index != files.startIndex else {
                deletionAlert = .latest
                return
            }

            var coordinationError: NSError?
            var removalError: Error?
            NSFileCoordinator().coordinate(writingItemAt: file.url, options: .forDeleting, error: &coordinationError) { url in
                do { try FileManager.default.removeItem(at: url) } catch { removalError = error }
            }
            if let coordinationError { throw coordinationError }
            if let removalError { throw removalError }
            list.files = readLocalBackups()
        } catch {
            deletionAlert = .failure(error.localizedDescription)
        }
    }

    private func openSelectedBackup() {
        // 一覧を閉じてから読み込み結果やシステムのファイル選択画面を表示する
        let selection = pendingSelection
        pendingSelection = nil
        switch selection {
        case .file(let candidate): restoreCandidate = candidate
        case .otherLocation: isPresentingImporter = true
        case nil: break
        }
    }

    /// iCloud Drive などの外部ファイルも読めるよう、ファイル協調を通して一時領域へ写してから読む
    nonisolated private static func readData(from url: URL) throws -> Data {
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

    @MainActor
    private func restoreBackup(from url: URL) async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            // 別の場所から選んだファイルも、拡張子とバックアップ形式を確認してから復元する
            let fileExtension = url.pathExtension.lowercased()
            guard fileExtension.isEmpty || fileExtension == "json" else {
                throw SokoneBackup.RestoreError.notBackup
            }
            // 価格記録は日付にかかわらず復元する
            // iCloudからのダウンロードを待つことがあるため、読み込みはメインスレッドの外で行う
            let data = try await Task.detached(priority: .userInitiated) { try Self.readData(from: url) }.value
            let backup = try SokoneBackup.decode(data)
            let stats = try backup.restore(in: modelContext)
            let message = "商品 \(stats.productCount)件・店舗 \(stats.storeCount)件\n\n記録 \(stats.recordAdded + stats.recordUpdated)件（追加 \(stats.recordAdded)・上書き \(stats.recordUpdated)）"
            result = .init(title: "読み込みました", message: message)
        } catch {
            result = .init(title: "読み込めませんでした", message: error.localizedDescription)
        }
    }
}

// MARK: アプリについて

/// 取扱説明をアプリ内の Safari で開く。ページが見つからないときは知らせる
private struct GuideRow: View {
    private struct GuideRequest: Identifiable {
        let id = UUID()
        let url: URL
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var guideRequest: GuideRequest?
    @State private var isChecking = false
    @State private var showsUnavailable = false

    var body: some View {
        Button { Task { await openGuide() } } label: {
            SettingsRowLabel(title: "取扱説明", systemImage: "book", busy: isChecking)
        }
        .disabled(isChecking)
        .sheet(item: $guideRequest) { request in
            // 確認済みのURLを表示要求と一緒に渡し、初回もページを開く
            SafariView(url: request.url).ignoresSafeArea()
                .opaqueSheetBackground(.systemBackground)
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
        if available { guideRequest = GuideRequest(url: url) } else { showsUnavailable = true }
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
