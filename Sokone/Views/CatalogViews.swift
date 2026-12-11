//
//  商品と店舗の一覧・編集
//  同名の候補を容量と住所で見分けられるようにする
//

import CoreLocation
import SafariServices
import StoreKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

extension Store {
    var choice: CatalogChoice { CatalogChoice(id: id, name: name, detail: address, archived: archived) }
    // 店舗の選択やグラフの絞り込みで同じ固定候補を使う
    static var unknownChoice: CatalogChoice {
        CatalogChoice(id: unknownID, name: unknownName, detail: "", archived: false)
    }

    // 店舗の選択と編集では、保存済みの価格記録が多い店舗を先に並べる
    static func choicesByReferenceCount(_ stores: [Store], records: [PriceRecord]) -> [CatalogChoice] {
        var counts: [UUID: Int] = [:]
        for record in records { counts[record.storeID, default: 0] += 1 }
        return stores.sorted { left, right in
            let leftCount = counts[left.id, default: 0]
            let rightCount = counts[right.id, default: 0]
            if leftCount != rightCount { return rightCount < leftCount }
            let nameOrder = left.name.localizedStandardCompare(right.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            let addressOrder = left.address.localizedStandardCompare(right.address)
            if addressOrder != .orderedSame { return addressOrder == .orderedAscending }
            return left.id.uuidString < right.id.uuidString
        }.map(\.choice)
    }
}

extension ModelContext {
    /// 新しい商品・店舗を保存する。失敗したら取り消して false
    func saveNew(_ item: some PersistentModel) -> Bool {
        insert(item)
        do {
            try save()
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
    let tags: [String]
    let selection: TagFilter
    let onSelect: (TagFilter) -> Void

    @AppStorage("catalogTagPanelRows") private var preferredRows = 3
    @State private var rowHeight = CompactCatalogSpacing.minimumHeight
    @State private var contentHeight: CGFloat = 0
    @GestureState private var dragOffset: CGFloat = 0
    private let rowSpacing = CompactCatalogSpacing.vertical

    private var rowPitch: CGFloat { rowHeight + rowSpacing }
    private var maximumHeight: CGFloat { max(rowHeight, contentHeight) }
    private var maximumRows: Int { rowCount(at: maximumHeight) }

    private var restingHeight: CGFloat {
        let requested = CGFloat(max(1, preferredRows)) * rowPitch - rowSpacing
        // 最初のレイアウト後、タグが少ない場合は実際の行数まで縮める
        return 0 < contentHeight ? boundedHeight(requested) : requested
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
            .frame(height: dragOffset == 0 ? restingHeight : boundedHeight(restingHeight + dragOffset))
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)

            if 1 < maximumRows { resizeHandle }
            if tags.isEmpty {
                Text("商品編集でタグを追加できます").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var resizeHandle: some View {
        Capsule()
            .fill(Color(uiColor: .tertiaryLabel))
            .frame(width: 44, height: 5)
            // 横幅いっぱいのドラッグ領域を使いながら、上下の余白を少し詰める
            .frame(maxWidth: .infinity, minHeight: 22)
            .contentShape(Rectangle())
            // ハンドルの位置が変わっても、画面上の指の移動量を使う
            .highPriorityGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .updating($dragOffset) { value, offset, _ in offset = value.translation.height }
                .onEnded { value in
                    // 指を離したら最も近い行数に揃え、次回もその高さで開く
                    preferredRows = rowCount(at: boundedHeight(restingHeight + value.translation.height))
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("タグパネルの高さ")
            .accessibilityValue(Text("\(rowCount(at: restingHeight))行"))
            .accessibilityAdjustableAction { direction in
                let current = rowCount(at: restingHeight)
                switch direction {
                case .increment: preferredRows = min(current + 1, maximumRows)
                case .decrement: preferredRows = max(1, current - 1)
                @unknown default: break
                }
            }
    }

    private func boundedHeight(_ height: CGFloat) -> CGFloat {
        min(max(rowHeight, height), maximumHeight)
    }

    private func rowCount(at height: CGFloat) -> Int {
        max(1, Int(((height + rowSpacing) / rowPitch).rounded()))
    }

    private func chip(_ title: String, filter: TagFilter, muted: Bool = false) -> some View {
        CatalogCapsule(title: title, selected: selection == filter, muted: muted,
                       minHeight: CompactCatalogSpacing.minimumHeight, style: .lemon) { onSelect(filter) }
    }
}

struct CatalogHome: View {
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
        var latest: PriceRecord?
    }

    private struct ProductRow: Identifiable {
        let product: Product
        let purchases: Int
        let latestDay: Int?
        let price: Decimal?
        var id: UUID { product.id }
    }

    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \Product.name) private var products: [Product]
    @Query(sort: \ProductTag.name) private var registeredTags: [ProductTag]
    @Query(sort: \Store.name) private var stores: [Store]
    @Query private var records: [PriceRecord]
    @AppStorage("catalogSortOrder") private var sortOrder: SortOrder = .manual
    @AppStorage("catalogSortAscending") private var sortAscending = false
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

    private var activeProducts: [Product] { products.filter { !$0.archived } }

    // 一覧の入力やボタンの高さは保ち、標準行の上下余白だけを詰める
    private let compactRowInsets = EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)

    // 割り当て前のタグもマスターから読み、追加後に一覧へ反映する
    private var availableTags: [String] { catalogTags(products, including: registeredTags.map(\.name)).map(\.name) }

    var body: some View {
        VStack(spacing: 0) {
            // 保存済みの価格記録が50件を超えたときだけ広告を読み込む
            if 50 < records.count {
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
                .sheet(isPresented: $showingSettings) { SettingsView() }
            }
            .clipped()
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var productList: some View {
        let tags = availableTags
        // 商品名検索とタグの絞り込みを、通常の商品とアーカイブの両方に適用する
        let matching = products.filter(matches)
        let rows = sortedRows(for: matching.filter { !$0.archived })
        let archived = matching.filter(\.archived)
        return List {
            Section {
                CatalogTagPanel(tags: tags, selection: tagFilter) { filter in
                    tagFilter = tagFilter == filter ? .all : filter
                    searchFocused = false
                }
                .listRowInsets(compactRowInsets)
                .listRowBackground(tagPanelColor)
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
                // 先頭の見出しに付く既定の上余白を打ち消し、タイトルとの間を詰める
                .padding(.top, -12)
            }
            Section {
                // 検索欄と商品行を同じセクションに入れ、ひとつのパネルにする
                productControls(showsPriceHeader: !rows.isEmpty && !productEditMode.isEditing)
                    .listRowInsets(compactRowInsets)
                if reorderError { Text("商品順を保存できませんでした").foregroundStyle(.red) }
                if matching.isEmpty {
                    Text(products.isEmpty ? "商品がありません" : "条件に一致する商品がありません")
                        .foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    productButton(row.product, price: row.price, isReordering: productEditMode.isEditing)
                        .listRowInsets(compactRowInsets)
                }
                .onMove(perform: sortOrder == .manual ? { moveProducts($0, to: $1, in: rows) } : nil)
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
            Text("\(Product.registrationLimitMessage)\n表示中の商品をアーカイブすると、新しい商品を追加できます。\n\n\(Product.paidPlanNote)")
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
                「タグ」見出しの右にある「編集」から、タグの追加・名前の変更・削除ができます。タグを削除すると、商品からもそのタグが外れます。
                """)
        }
        .sheet(isPresented: $showingProductHelp) {
            HelpTextSheet(text: """
                **商品の登録方法**
                「探して無ければ追加」に商品名を入力します。一覧に同じ商品があれば、その商品を使います。見つからなければ、16文字以内の商品名を入力して右の「＋」をタップします。

                登録後に開く商品編集画面で、必要に応じてメモやタグを追加できます。

                **登録した商品を開く**
                商品の行をタップすると「価格の推移」が開きます。価格を追加するには「今日の価格を比較して記録する」、商品名やタグなどを変更するには商品欄の「編集」をタップします。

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
        }
    }

    private func productControls(showsPriceHeader: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                CatalogSearchBar(text: $search, focused: $searchFocused,
                                 searchLabel: "商品を探して無ければ追加", addLabel: "商品を追加",
                                 canAdd: newProductName != nil, onAdd: addProduct)
                sortControls
            }
            .background {
                // 背景だけを検索とソートの周囲に広げ、行の高さや余白は変えない
                RoundedRectangle(cornerRadius: 12).fill(productControlsColor)
                    .padding(.horizontal, -6)
                    .padding(.vertical, -2)
            }
            if showsPriceHeader {
                Text("直近の買い値")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    // ダークモードでは同じ色味を暗い面に使い、文字のコントラストを保つ
    private var tagPanelColor: Color {
        colorScheme == .dark ? Color(red: 0.20, green: 0.17, blue: 0.10) : Color(red: 1, green: 0.96, blue: 0.80)
    }

    private var productControlsColor: Color {
        colorScheme == .dark ? Color(red: 0.09, green: 0.18, blue: 0.25) : Color(red: 0.92, green: 0.97, blue: 1)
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
        }
    }

    private func matches(_ product: Product) -> Bool {
        let tags = product.tags.map(searchKey)
        switch tagFilter {
        case .all: break
        case .untagged: guard tags.isEmpty else { return false }
        case .tag(let tag): guard tags.contains(tag) else { return false }
        }
        let keyword = searchKey(search)
        return keyword.isEmpty || searchKey(product.name).contains(keyword)
    }

    private func sortedRows(for products: [Product]) -> [ProductRow] {
        // 履歴は商品ごとに集計し、税込単価は各商品の直近の記録からだけ読む
        let ids = Set(products.map(\.id))
        var history: [UUID: ProductHistory] = [:]
        for record in records where ids.contains(record.productID) {
            var summary = history[record.productID] ?? ProductHistory()
            if record.wasPurchased == true { summary.purchases += 1 }
            // 記録日の並べ替えには購入の有無や単価にかかわらず、記録に指定された日付を使う
            summary.latestDay = max(summary.latestDay ?? record.day, record.day)
            if 0 < record.quantity {
                if let latest = summary.latest {
                    if (latest.day, latest.createdAt) < (record.day, record.createdAt) { summary.latest = record }
                } else {
                    summary.latest = record
                }
            }
            history[record.productID] = summary
        }
        let rows = products.map { product in
            let summary = history[product.id]
            return ProductRow(product: product, purchases: summary?.purchases ?? 0,
                              latestDay: summary?.latestDay, price: summary?.latest?.comparablePrice)
        }
        // 絞り込みに合う新規商品だけを、追加が新しい順に先頭へ並べる
        let newOrder = Dictionary(uniqueKeysWithValues: newlyAddedProductIDs.reversed().enumerated().map { ($0.element, $0.offset) })
        return rows.sorted { lhs, rhs in
            let left = newOrder[lhs.id] ?? Int.max
            let right = newOrder[rhs.id] ?? Int.max
            return left == right ? ordered(lhs, rhs) : left < right
        }
    }

    private func ordered(_ lhs: ProductRow, _ rhs: ProductRow) -> Bool {
        switch sortOrder {
        case .manual:
            return manualPrecedes(lhs.product, rhs.product)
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
        return namePrecedes(lhs.product, rhs.product)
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

    private func moveProducts(_ source: IndexSet, to destination: Int, in rows: [ProductRow]) {
        var moved = rows.map(\.product)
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
        // 未記録の商品も、最初に開くのは価格の推移画面
        (price.map { yenText($0) } ?? Text("記録なし"))
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.55)
            .padding(.horizontal, 12)
            .frame(minWidth: 100, minHeight: 44)
            // 商品行全体で遷移するため、金額は文字だけで表示する
            .foregroundStyle(price == nil ? Color.secondary : Color.primary)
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
        if context.saveNew(product) {
            showNewProductFirst(product)
            openProduct(product)
        } else {
            editorRequest = CatalogEditRequest(name: name)
        }
    }

    private func showNewProductFirst(_ product: Product) {
        // 検索を解除すると、追加された商品と既存の商品を同じ一覧で確認できる
        newlyAddedProductIDs.append(product.id)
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
    private static let memoLimit = 200
    private static let archiveTitle: LocalizedStringKey = "アーカイブ（非表示にする）"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Product.name) private var products: [Product]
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
                        .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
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
        // 登録済みの商品を開いたときだけタイトルに編集アイコンを付ける
        .modifier(EditorNavigation(title: product == nil ? "商品を追加" : "商品編集",
                                   titleIcon: product == nil ? nil : "square.and.pencil",
                                   hasChanges: hasChanges, showsCloseButton: !isPushed,
                                   canSave: (1...16).contains(clean(name).count),
                                   onCancel: { dismiss() }, onSave: save))
    }

    private var tagSection: some View {
        let candidate = clean(tagSearch)
        let keyword = searchKey(candidate)
        let selected = Set(tags.map(searchKey))
        let extraNames = registeredTags.map(\.name) + newTagNames + tags + (product?.tags ?? [])
        let known = catalogTags(products, including: extraNames).map(\.name)
        let visibleTags = known.filter { keyword.isEmpty || searchKey($0).contains(keyword) }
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
                        CatalogCapsule(title: tag, selected: selected.contains(key), minHeight: CompactCatalogSpacing.minimumHeight) {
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
            if !archived, product == nil || product?.archived == true, try !context.hasActiveProductSlot() {
                if product == nil {
                    error = Product.registrationLimitMessage + "\n" + Product.paidPlanNote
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
            for name in namesToKeep where !registeredKeys.contains(searchKey(name)) {
                context.insert(ProductTag(name: name))
            }
            item.name = clean(name)
            let savedMemo = memoToSave
            item.memo = savedMemo.isEmpty ? nil : savedMemo
            item.tags = tags
            item.archived = archived
            if product == nil { context.insert(item) }
            try context.save()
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
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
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
            .background(Color(uiColor: .secondarySystemFill), in: Capsule())

            Button(action: onAdd) {
                Label(addLabel, systemImage: "plus.circle.fill").labelStyle(.iconOnly)
                    .font(.title2)
                    // 追加できるときだけ、薄めずにアプリのアクセント色で示す
                    .foregroundStyle(canAdd ? Color.accentColor : Color(uiColor: .tertiaryLabel))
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
        CatalogSheet(title: store == nil ? "店舗を追加" : "店舗編集", isInputFocused: focusedField != nil,
                     background: Color(uiColor: .systemGroupedBackground), showsCancel: true) {
            // 入力欄と補足が実際に占める高さでシートを調整する
            VStack(alignment: .leading, spacing: 12) {
                storeInfo
                if store != nil {
                    archiveRow
                        .padding(.horizontal, 16)
                        .frame(minHeight: 48)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        } actions: {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save).disabled(!canSave)
            }
        }
        .sheet(isPresented: $showingArchiveHelp) {
            HelpTextSheet(text: """
                **店舗をアーカイブする**
                アーカイブをオンにして保存すると、新しい記録の店舗一覧からその店舗が消えます。その店舗を使った過去の記録には、引き続き店舗名が表示されます。

                店舗一覧に戻すには、「店舗編集」でアーカイブをオフにして保存してください。
                """)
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
        HStack(spacing: 6) {
            Text(Self.archiveTitle).oneLineName().accessibilityHidden(true)
            // ヘルプとアーカイブの切り替えを独立して操作できるようにする
            panelHelpButton("アーカイブのヘルプ") {
                focusedField = nil
                showingArchiveHelp = true
            }
            Spacer(minLength: 0)
            Toggle(Self.archiveTitle, isOn: $archived)
                .labelsHidden()
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func save() {
        guard canSave else { return }
        let item = store ?? Store(name: clean(name))
        item.name = clean(name)
        item.address = clean(address)
        item.phone = clean(phone)
        item.archived = archived
        if store == nil { context.insert(item) }
        do {
            try context.save()
            onSave(item)
            dismiss()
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
                        SettingsRowLabel(title: "位置情報取得の許可を変更する", systemImage: "location",
                                         note: locationAuthorizationNote)
                    }
                } footer: {
                    // ボタンの下に位置情報の用途を表示する
                    Text("店舗の自動選択に使用します")
                }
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

/// 設定画面の操作行。アイコン・太字の見出し・補足を並べる
private struct SettingsRowLabel: View {
    let title: LocalizedStringKey
    let systemImage: String
    var note: LocalizedStringKey?
    var busy = false

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.body.weight(.bold))
                    if busy { ProgressView().scaleEffect(0.8) }
                }
                if let note {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: systemImage).symbolRenderingMode(.hierarchical)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: バックアップ

/// バックアップファイルの中身。端末に保存している全項目をそのまま持つ
private struct SokoneBackup: Codable {
    static let productName = "Sokone"
    static let currentVersion = 1

    var productName: String
    var version: Int
    var exportedAt: Date
    var products: [ProductBackup]
    var tags: [TagBackup]
    var stores: [StoreBackup]
    var records: [RecordBackup]

    struct ProductBackup: Codable {
        var id: UUID
        var name: String
        var capacity: String
        var unit: String
        var listPrice: Int?
        var target: Int?
        var priceTaxRate: Int?
        var priceContentData: Data?
        var lastSelectedStoreID: UUID?
        var tagNames: String?
        var manualOrder: Int?
        var memo: String?
        var viewCount: Int?
        var archived: Bool
    }

    struct TagBackup: Codable {
        var key: String
        var name: String
    }

    struct StoreBackup: Codable {
        var id: UUID
        var name: String
        var address: String
        var phone: String
        var archived: Bool
        var pricingData: Data?
    }

    struct RecordBackup: Codable {
        var id: UUID
        var productID: UUID
        var storeID: UUID
        var day: Int
        var listPrice: Int?
        var inputData: Data
        var resultData: Data
        var quantity: Int
        var total: Int
        var effectiveTotal: Int
        var isDirect: Bool
        var wasPurchased: Bool?
        var memo: String?
        var calculationVersion: Int
        var createdAt: Date
    }
}

private extension SokoneBackup.ProductBackup {
    init(_ p: Product) {
        self.init(id: p.id, name: p.name, capacity: p.capacity, unit: p.unit, listPrice: p.listPrice, target: p.target,
                  priceTaxRate: p.priceTaxRate, priceContentData: p.priceContentData,
                  lastSelectedStoreID: p.lastSelectedStoreID, tagNames: p.tagNames, manualOrder: p.manualOrder,
                  memo: p.memo, viewCount: p.viewCount, archived: p.archived)
    }

    func apply(to p: Product) {
        p.name = name
        p.capacity = capacity
        p.unit = unit
        p.listPrice = listPrice
        p.target = target
        p.priceTaxRate = priceTaxRate
        p.priceContentData = priceContentData
        p.lastSelectedStoreID = lastSelectedStoreID
        p.tagNames = tagNames
        p.manualOrder = manualOrder
        p.memo = memo
        p.viewCount = viewCount
        p.archived = archived
    }
}

private extension SokoneBackup.StoreBackup {
    init(_ s: Store) {
        self.init(id: s.id, name: s.name, address: s.address, phone: s.phone, archived: s.archived,
                  pricingData: s.pricingData)
    }

    func apply(to s: Store) {
        s.name = name
        s.address = address
        s.phone = phone
        s.archived = archived
        s.pricingData = pricingData
    }
}

private extension SokoneBackup.RecordBackup {
    init(_ r: PriceRecord) {
        self.init(id: r.id, productID: r.productID, storeID: r.storeID, day: r.day, listPrice: r.listPrice,
                  inputData: r.inputData, resultData: r.resultData, quantity: r.quantity, total: r.total,
                  effectiveTotal: r.effectiveTotal, isDirect: r.isDirect, wasPurchased: r.wasPurchased, memo: r.memo,
                  calculationVersion: r.calculationVersion, createdAt: r.createdAt)
    }

    func makeRecord() -> PriceRecord {
        PriceRecord(id: id, productID: productID, storeID: storeID, day: day, listPrice: listPrice,
                    inputData: inputData, resultData: resultData, quantity: quantity, total: total,
                    effectiveTotal: effectiveTotal, isDirect: isDirect, wasPurchased: wasPurchased, memo: memo,
                    calculationVersion: calculationVersion, createdAt: createdAt)
    }

    func apply(to r: PriceRecord) {
        // 取り込みで店舗や保存時刻が変わったら、元の端末内の測位結果を無効にする
        if r.storeID != storeID || r.createdAt != createdAt { r.storeLocationData = nil }
        r.productID = productID
        r.storeID = storeID
        r.day = day
        r.listPrice = listPrice
        r.inputData = inputData
        r.resultData = resultData
        r.quantity = quantity
        r.total = total
        r.effectiveTotal = effectiveTotal
        r.isDirect = isDirect
        r.wasPurchased = wasPurchased
        r.memo = PriceRecord.normalizedMemo(memo)
        r.calculationVersion = calculationVersion
        r.createdAt = createdAt
    }
}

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
                let products: [SokoneBackup.ProductBackup] =
                    try modelContext.fetch(FetchDescriptor<Product>()).map { SokoneBackup.ProductBackup($0) }
                let tags: [SokoneBackup.TagBackup] =
                    try modelContext.fetch(FetchDescriptor<ProductTag>()).map { SokoneBackup.TagBackup(key: $0.key, name: $0.name) }
                let stores: [SokoneBackup.StoreBackup] =
                    try modelContext.fetch(FetchDescriptor<Store>()).map { SokoneBackup.StoreBackup($0) }
                let records: [SokoneBackup.RecordBackup] =
                    try modelContext.fetch(FetchDescriptor<PriceRecord>()).map { SokoneBackup.RecordBackup($0) }
                let backup = SokoneBackup(productName: SokoneBackup.productName, version: SokoneBackup.currentVersion,
                                          exportedAt: .now, products: products, tags: tags, stores: stores, records: records)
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

    private struct ImportResult: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    private enum ImportError: LocalizedError {
        case notBackup, newerVersion, productLimit

        var errorDescription: String? {
            switch self {
            case .notBackup: "底値メモのバックアップではありません"
            case .newerVersion: "新しいバージョンの底値メモで書き出したファイルです\n\nアプリを更新してから読み込んでください"
            case .productLimit: Product.registrationLimitMessage
            }
        }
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
                    result = .init(title: "読み込みました", message: try importBackup(from: readData(from: url)))
                } catch {
                    result = .init(title: "読み込めませんでした", message: error.localizedDescription)
                }
            case .failure(let error):
                result = .init(title: "読み込めませんでした", message: error.localizedDescription)
            }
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

    /// ID（タグは検索キー）で照合して上書きし、無ければ追加する。結果の件数を返す
    private func importBackup(from data: Data) throws -> String {
        let backup: SokoneBackup
        do {
            backup = try JSONDecoder().decode(SokoneBackup.self, from: data)
        } catch {
            throw ImportError.notBackup
        }
        guard backup.productName == SokoneBackup.productName else { throw ImportError.notBackup }
        guard backup.version <= SokoneBackup.currentVersion else { throw ImportError.newerVersion }

        // 保存に失敗したとき取り込み分だけを取り消せるよう、それまでの編集を先に保存する
        if modelContext.hasChanges { try modelContext.save() }

        let products = Dictionary(try modelContext.fetch(FetchDescriptor<Product>()).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        // 既存商品のアーカイブ状態が変わる場合も含め、取り込み後の表示中の商品数を確認する
        var archiveStates = products.mapValues(\.archived)
        let activeCount = archiveStates.values.lazy.filter { !$0 }.count
        for item in backup.products { archiveStates[item.id] = item.archived }
        let importedActiveCount = archiveStates.values.lazy.filter { !$0 }.count
        guard importedActiveCount <= max(activeCount, Product.registrationLimit) else {
            throw ImportError.productLimit
        }
        for item in backup.products {
            if let product = products[item.id] {
                item.apply(to: product)
            } else {
                let product = Product(name: item.name)
                product.id = item.id
                item.apply(to: product)
                modelContext.insert(product)
            }
        }

        let tags = Dictionary(try modelContext.fetch(FetchDescriptor<ProductTag>()).map { ($0.key, $0) },
                              uniquingKeysWith: { first, _ in first })
        for item in backup.tags {
            // タグは名前の候補なので件数には数えない
            if let tag = tags[item.key] {
                tag.name = item.name
            } else {
                let tag = ProductTag(name: item.name)
                tag.key = item.key
                modelContext.insert(tag)
            }
        }

        let stores = Dictionary(try modelContext.fetch(FetchDescriptor<Store>()).map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        // 固定候補のIDは店舗マスターとして復元しない
        for item in backup.stores where item.id != Store.unknownID {
            if let store = stores[item.id] {
                item.apply(to: store)
            } else {
                let store = Store(name: item.name)
                store.id = item.id
                item.apply(to: store)
                modelContext.insert(store)
            }
        }

        let records = Dictionary(try modelContext.fetch(FetchDescriptor<PriceRecord>()).map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })
        var recordAdded = 0, recordUpdated = 0
        for item in backup.records {
            if let record = records[item.id] {
                item.apply(to: record)
                recordUpdated += 1
            } else {
                modelContext.insert(item.makeRecord())
                recordAdded += 1
            }
        }

        do {
            try modelContext.save()
        } catch {
            // 保存できなかった取り込み分は画面に残さない
            modelContext.rollback()
            throw error
        }
        return "商品 \(backup.products.count)件・店舗 \(backup.stores.count)件\n\n価格の記録 \(backup.records.count)件（追加 \(recordAdded)・上書き \(recordUpdated)）"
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
            if let guideURL { SafariView(url: guideURL).ignoresSafeArea() }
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
