//
//  商品の価格推移と履歴
//  記録時の1点あたりの税込支払額を日別・店舗別に比較する
//

import Charts
import SwiftData
import SwiftUI

struct ProductDetail: View {
    private enum Page: Hashable {
        case editRecord(UUID)
        case overview
    }

    @Environment(\.modelContext) private var context
    @Query private var records: [PriceRecord]
    @Query(sort: \Store.name) private var stores: [Store]
    let product: Product
    @Binding private var path: NavigationPath
    @State private var editProduct = false
    @State private var chartBubble: ChartBubble?
    @State private var deleteCandidate: PriceRecord?
    @State private var showDelete = false
    @State private var error: String?
    @State private var savedRecordsAwaitingQuery: [UUID: PriceRecord] = [:]
    @State private var selectedBasis: PriceBasis?

    init(product: Product, path: Binding<NavigationPath>) {
        self.product = product
        _path = path
        let productID = product.id
        _records = Query(filter: #Predicate<PriceRecord> { $0.productID == productID },
                         sort: [SortDescriptor(\PriceRecord.day, order: .reverse),
                                SortDescriptor(\PriceRecord.createdAt, order: .reverse)])
    }

    var body: some View {
        let history = visibleRecords
        // 価格比較から記録するときも、商品ごとの店舗を初期値にする
        let priorStore = product.preferredStore(in: stores, history: history)
        // 税率をまだ設定していない商品では、直接入力以外の直近の記録から引き継ぐ
        let priorRate = product.priceTaxRate == nil
            ? history.lazy.filter { !$0.isDirect }.compactMap { $0.input?.rate }.first : nil
        let basis = comparisonBasis
        let storePrices = storePrices(for: basis)
        PriceEditor(product: product, priorStore: priorStore, priorRate: priorRate, comparisonBasis: basis,
                    onRecordSaved: showSavedRecord) {
            Section {
                NavigationLink(value: Page.overview) {
                    Label("価格の推移・商品情報", systemImage: "chart.xyaxis.line")
                }
            }
            Section {
                comparisonBasisPicker
                if storePrices.isEmpty {
                    Text("価格の記録がありません").foregroundStyle(.secondary)
                } else {
                    ForEach(storePrices, id: \.latest.id) { item in
                        recordRow(item.latest) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(storeName(item.latest.storeID)).font(.headline).oneLineName()
                                PricePair(bottom: item.bottom, latest: item.price,
                                          latestNote: RecordDay.label(item.latest.day))
                            }
                        }
                    }
                }
            } header: {
                panelHeading("店舗別の価格一覧")
            } footer: {
                if !storePrices.isEmpty { Text("\(basis.label)の支払額") }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(product.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(for: Page.self) { page in
            destination(page)
        }
        .onChange(of: records.map(\.id)) { _, ids in
            for id in ids where savedRecordsAwaitingQuery[id] != nil {
                savedRecordsAwaitingQuery.removeValue(forKey: id)
            }
        }
        .confirmationDialog("この価格記録を削除しますか？", isPresented: $showDelete, titleVisibility: .visible) {
            deleteActions
        }
    }

    private var visibleRecords: [PriceRecord] {
        // SwiftDataの検索結果が更新されるまで、保存済みの記録を補って表示する
        guard !savedRecordsAwaitingQuery.isEmpty else { return records }
        let queryIDs = Set(records.map(\.id))
        let pending = savedRecordsAwaitingQuery.values.filter { !queryIDs.contains($0.id) }
        return (records + pending).sorted(using: [SortDescriptor(\PriceRecord.day, order: .reverse),
                                                  SortDescriptor(\PriceRecord.createdAt, order: .reverse)])
    }

    private func showSavedRecord(_ record: PriceRecord) {
        guard record.productID == product.id, !records.contains(where: { $0.id == record.id }) else { return }
        savedRecordsAwaitingQuery[record.id] = record
    }

    private var comparisonBases: [PriceBasis] {
        let recorded = Set(visibleRecords.compactMap { $0.result?.contentBasis })
        return [.item] + PriceBasis.allCases.filter { recorded.contains($0) }
    }

    private var comparisonBasis: PriceBasis {
        let options = comparisonBases
        if let selectedBasis, options.contains(selectedBasis) { return selectedBasis }
        // 内容量を記録した商品では換算価格から開き、1点単位も選べるようにする
        return options.last ?? .item
    }

    @ViewBuilder
    private var comparisonBasisPicker: some View {
        let options = comparisonBases
        if 1 < options.count {
            Dropdown(title: "比較単位", selection: Binding(get: { comparisonBasis }, set: { selectedBasis = $0 }),
                     options: options) { $0.label }
        }
    }

    private func storePrices(for basis: PriceBasis) -> [(latest: PriceRecord, price: Decimal, bottom: Decimal?)] {
        // しばらく記録していない店舗も見られるよう、全期間の記録から店舗を拾う
        let today = RecordDay.key(.now)
        let comparable = visibleRecords.filter { $0.price(for: basis) != nil }
        let byStore = Dictionary(grouping: comparable, by: \.storeID)
        // visibleRecords は新しい順なので、各店舗の先頭が直近の記録
        let items: [(latest: PriceRecord, price: Decimal, bottom: Decimal?)] = byStore.values.compactMap { records in
            guard let latest = records.first, let price = latest.price(for: basis) else { return nil }
            return (latest, price, PriceStats.through(today, in: records, basis: basis).minimum)
        }
        // 90日間の底値が安い順。底値の無い店舗は直近の記録が新しい順で後ろに並べる
        return items.sorted { a, b in
            switch (a.bottom, b.bottom) {
            case let (x?, y?) where x != y: x < y
            case (_?, nil): true
            case (nil, _?): false
            default: (a.latest.day, a.latest.createdAt) > (b.latest.day, b.latest.createdAt)
            }
        }
    }

    // 店舗別の価格一覧からも、履歴と同じように元の記録を編集・削除できる
    private func recordRow(_ record: PriceRecord) -> some View {
        recordRow(record) { RecordSummary(record: record, store: storeName(record.storeID)) }
    }

    private func recordRow(_ record: PriceRecord, @ViewBuilder label: () -> some View) -> some View {
        NavigationLink(value: Page.editRecord(record.id), label: label)
        .swipeActions {
            Button("削除", role: .destructive) {
                deleteCandidate = record
                showDelete = true
            }
        }
        .contextMenu {
            Button("編集", systemImage: "pencil") { path.append(Page.editRecord(record.id)) }
            Button(role: .destructive) {
                deleteCandidate = record
                showDelete = true
            } label: {
                Label("削除", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private var deleteActions: some View {
        Button("削除", role: .destructive, action: deleteRecord)
        Button("キャンセル", role: .cancel) { deleteCandidate = nil }
    }

    @ViewBuilder
    private func destination(_ page: Page) -> some View {
        // 保存済みの記録と価格の推移は広告の下で開く
        switch page {
        case .editRecord(let id):
            priceRecordEditor(visibleRecords.first { $0.id == id })
        case .overview:
            overview
        }
    }

    private var overview: some View {
        let records = visibleRecords
        let basis = comparisonBasis
        let stats = PriceStats.through(RecordDay.key(.now), in: records, basis: basis)
        return Form {
            Section {
                comparisonBasisPicker
                PriceHistoryChart(records: records, stores: stores, basis: basis) { chartBubble = $0 }
            } header: {
                panelHeading("価格の推移")
            }
            if let latest = records.first(where: { $0.price(for: basis) != nil }), let price = latest.price(for: basis) {
                Section {
                    PriceComparison(price: price, stats: PriceStats.before(latest.day, in: records, basis: basis),
                                    basis: basis)
                    Text("\(RecordDay.label(latest.day)) · \(storeName(latest.storeID))")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: {
                    panelHeading("直近の価格")
                }
            }
            if let minimum = stats.minimum {
                Section {
                    LabeledContent("最安値", value: yen(minimum))
                    if let median = stats.median { LabeledContent("中央値", value: yen(median)) }
                } header: {
                    panelHeading("過去90日間")
                }
            }
            Section {
                if !product.packageLabel.isEmpty { LabeledContent("容量", value: product.packageLabel) }
                if let listPrice = product.listPrice { LabeledContent("定価（税抜）", value: yen(listPrice)) }
                if product.archived { Label("アーカイブ（非表示）", systemImage: "archivebox") }
                Button("商品を編集", systemImage: "pencil") { editProduct = true }
            } header: {
                panelHeading("商品情報")
            }
            if !records.isEmpty {
                Section {
                    ForEach(records) { record in recordRow(record) }
                } header: {
                    panelHeading("記録一覧")
                }
            }
        }
        .overlay { ChartBubbleLayer(bubble: chartBubble) }
        .navigationTitle(product.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .sheet(isPresented: $editProduct) { ProductEditor(product: product) }
        .confirmationDialog("この価格記録を削除しますか？", isPresented: $showDelete, titleVisibility: .visible) {
            deleteActions
        }
    }

    private func storeName(_ id: UUID) -> String { stores.first(where: { $0.id == id })?.name ?? "店舗不明" }

    private func deleteRecord() {
        guard let record = deleteCandidate else { return }
        let id = record.id
        defer { deleteCandidate = nil }
        do {
            try context.deletePriceRecord(record)
            savedRecordsAwaitingQuery.removeValue(forKey: id)
        } catch {
            self.error = "価格記録を削除できませんでした"
        }
    }
}

struct PriceComparison: View {
    let price: Decimal
    let stats: PriceStats
    var basis: PriceBasis = .item
    var showsBuySignal = true
    var sparkles = false
    var isEstimate = false

    private var isNewBottom: Bool { stats.minimum.map { price < $0 } ?? false }
    private var highlight: Color { Color.accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("税込支払額・\(basis.label)").font(.caption).foregroundStyle(.secondary)
                yenText(price).font(.largeTitle.bold().monospacedDigit())
            }
            if let bottom = stats.minimum {
                let difference = price - bottom
                // 比較できる記録があり、底値と同額以下なら買いどきを示す
                if showsBuySignal && difference <= 0 {
                    Label("お買いどき！", systemImage: "checkmark.circle.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(highlight)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(highlight.opacity(0.18), in: Capsule())
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(difference == 0 ? "底値と同額" : "\(differenceText(difference))\(isNewBottom ? "安い" : "高い")")
                            .font(.title.bold().monospacedDigit())
                        if isNewBottom {
                            Label(isEstimate ? "底値候補" : "底値更新", systemImage: sparkles ? "sparkles" : "arrow.down")
                                .font(.caption.bold())
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(highlight.opacity(0.18), in: Capsule())
                                .rotationEffect(.degrees(sparkles ? -8 : 0))
                        }
                    }
                    .foregroundStyle(difference <= 0 ? highlight : Color.primary)
                    .scaleEffect(sparkles && isNewBottom ? 1.1 : 1, anchor: .leading)
                    Text(isEstimate ? "比較日を含む直近90日間の底値 \(yen(bottom))" : "記録日前の90日間の底値 \(yen(bottom))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("比較できる記録がありません").font(.caption).foregroundStyle(.secondary)
            }
            if let median = stats.median {
                let difference = price - median
                let percent = 0 < median ? (abs(difference) / median).formatted(.percent.precision(.fractionLength(0...1))) : nil
                let signed = difference == 0 ? "同額" : "\(differenceText(difference))\(difference < 0 ? "安い" : "高い")"
                Text("普段の価格 \(yen(median)) · \(signed)\(percent.map { "（\($0)）" } ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(highlight.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private func differenceText(_ difference: Decimal) -> String {
        // 表示できる桁より細かい差も同額と区別する
        let amount = abs(difference)
        return amount * 100 < 1 ? String(localized: "0.01円未満") : yen(amount)
    }
}

/// 直近90日の底値を左、直近の価格と日付・店舗を右に揃える
struct PricePair: View {
    let bottom: Decimal?
    let latest: Decimal?
    var latestNote: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(alignment: .bottom, spacing: 12) {
                Text("直近90日の底値").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text("直近の価格").multilineTextAlignment(.trailing)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            // 日付や店舗名が長くても、金額を同じ高さの行に保つ
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                (bottom.map { yenText($0) } ?? Text(verbatim: "—")).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                (latest.map { yenText($0) } ?? Text(verbatim: "—")).frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
            }
            .font(.headline)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.4)

            if let latestNote {
                Text(latestNote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct RecordSummary: View {
    let record: PriceRecord
    let store: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top) { details; Spacer(minLength: 12); price }
            VStack(alignment: .leading, spacing: 5) { details; price }
        }
        .accessibilityElement(children: .combine)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(store).font(.headline).oneLineName()
            Text(RecordDay.label(record.day) + (record.isDirect ? " · 直接入力" : ""))
                .font(.caption).foregroundStyle(.secondary)
            if let listPrice = record.listPrice { Text("記録時の定価 \(yen(listPrice))（税抜）").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var price: some View {
        VStack(alignment: .leading, spacing: 4) {
            (yenText(record.taxInclusiveUnitPrice) + Text(verbatim: 1 < record.quantity ? "／点" : ""))
                .font(.headline).monospacedDigit()
            if 1 < record.quantity {
                Text("合計 \(yen(record.taxInclusiveTotal))（\(record.quantity)点）")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let result = record.result, let basis = result.contentBasis, let price = result.price(for: basis) {
                Text("\(basis.label) \(yen(price))").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// どちらの履歴画面でも同じ編集フォームを開く
@ViewBuilder
private func priceRecordEditor(_ record: PriceRecord?) -> some View {
    if let record, record.input != nil {
        PriceEditor(record: record) { EmptyView() }
    } else {
        ContentUnavailableView("入力明細を開けません", systemImage: "exclamationmark.triangle")
            .navigationTitle("価格記録")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
    }
}

// 商品一覧の金額から開く、直近90日間のグラフと全期間の記録
struct PurchasePriceHistory: View {
    private enum SortOption: CaseIterable {
        case date, price

        var title: LocalizedStringKey {
            switch self {
            case .date: "日付"
            case .price: "価格"
            }
        }
    }

    private struct RecordRow: Identifiable {
        let record: PriceRecord
        let price: Decimal?
        var id: UUID { record.id }
    }

    private struct RecordDestination: Hashable {
        let id: UUID
    }

    @Query private var records: [PriceRecord]
    @Query(sort: \Store.name) private var stores: [Store]
    @State private var sortOption: SortOption = .date
    @State private var chartBubble: ChartBubble?
    @State private var ascending = false
    let product: Product
    let onAddRecord: () -> Void

    init(product: Product, onAddRecord: @escaping () -> Void) {
        self.product = product
        self.onAddRecord = onAddRecord
        let id = product.id
        _records = Query(filter: #Predicate<PriceRecord> { $0.productID == id },
                         sort: [SortDescriptor(\PriceRecord.day, order: .reverse),
                                SortDescriptor(\PriceRecord.createdAt, order: .reverse)])
    }

    var body: some View {
        // 商品ごとの比較単位で換算した税込価格を使い、推移は新しい順に最大10件の記録を対象にする
        let basis = basis
        let reference = PriceTrendReference(records, basis: basis)
        let recent = reference.recent
        // 横軸は最も古い記録から今日まで。記録が1日分だけでも幅を持たせる
        let today = RecordDay.key(.now)
        let newest = max(today, recent.first?.day ?? today)
        let window = min(recent.last?.day ?? today, RecordDay.offset(newest, by: -1))...newest
        let storeNames = Dictionary(uniqueKeysWithValues: stores.map { ($0.id, $0.name) })
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(product.name).font(.headline).oneLineName()
                    // メモは行数を制限せず、全文を折り返して表示する
                    if let memo = product.memo, !memo.isEmpty {
                        Text(memo).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // 商品名のすぐ下から、新しい価格の記録を始められるようにする
                Button(action: onAddRecord) {
                    Label("新しい価格を記録する", systemImage: "plus.circle.fill")
                }
            }
            Section {
                // グラフの基準と同じ買いどきの上限を、価格欄で確認できるようにする
                if let ceiling = reference.buyTimeCeiling {
                    priceSummaryRow("買いどき", value: decimalText(String(localized: "\(yen(ceiling))以下")),
                                    color: PriceHistoryChart.purchasedColor)
                }
                if let bottom = reference.bottom {
                    priceSummaryRow("底値", value: yenText(bottom), color: PriceHistoryChart.bottomColor)
                }
                PriceHistoryChart(records: recent, stores: stores, basis: basis, fixedWindow: window,
                                  buyTimeCeiling: reference.buyTimeCeiling) { chartBubble = $0 }
            } header: {
                // 「1点あたり」は商品の比較単位に合わせて「100gあたり」などに変わる
                panelHeading("\(basis.label)の税込価格")
            }
            Section {
                if records.isEmpty {
                    Text("価格の記録がありません").foregroundStyle(.secondary)
                } else {
                    sortButtons
                    ForEach(sortedRows) { row in
                        NavigationLink(value: RecordDestination(id: row.id)) {
                            recordLabel(row, storeName: storeNames[row.record.storeID] ?? "店舗不明")
                        }
                        // 上下の余白を詰めて、一度に多くの記録を見られるようにする
                        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
                    }
                }
            } header: {
                panelHeading("記録一覧")
            }
        }
        .listStyle(.insetGrouped)
        .overlay { ChartBubbleLayer(bubble: chartBubble) }
        // 見出しの無い最初のパネルは、記録の編集と同じくナビゲーションバーの直下から始める
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationDestination(for: RecordDestination.self) { destination in
            priceRecordEditor(records.first { $0.id == destination.id })
        }
        .navigationTitle("価格の推移")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    /// 商品詳細の比較単位と同じく、内容量を記録していれば換算単位（100gあたり等）を使う
    private var basis: PriceBasis {
        PriceTrendReference.preferredBasis(in: records)
    }

    private func priceSummaryRow(_ title: LocalizedStringKey, value: Text, color: Color) -> some View {
        LabeledContent {
            value.monospacedDigit()
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: "circle.fill").font(.caption).foregroundStyle(color)
            }
        }
    }

    // 商品一覧の並び替えボタンと同じ見た目にする
    private var sortButtons: some View {
        HStack(spacing: 4) {
            ForEach(SortOption.allCases, id: \.self) { option in
                let selected = option == sortOption
                Button {
                    // 同じ項目を押すと順序を反転し、項目を変えたときは降順から始める
                    ascending = selected ? !ascending : false
                    sortOption = option
                } label: {
                    HStack(spacing: 4) {
                        Text(option.title)
                            .lineLimit(1).minimumScaleFactor(0.5).allowsTightening(true)
                        if selected {
                            Image(systemName: "line.3.horizontal.decrease")
                                .font(.caption.weight(.bold))
                                .scaleEffect(x: 1, y: ascending ? -1 : 1)
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(selected ? Color.accentColor.opacity(0.14) : Color(uiColor: .systemBackground),
                                in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.35))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityValue(selected ? (ascending ? Text("昇順") : Text("降順")) : Text(""))
            }
        }
        .padding(2)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.28)) }
    }

    private var sortedRows: [RecordRow] {
        // 単価を先に求め、価格が同じ場合は日付の新しい順に並べる
        let rows = records.map { record in
            RecordRow(record: record, price: 0 < record.quantity ? record.price(for: basis) : nil)
        }
        return rows.sorted { lhs, rhs in
            if sortOption == .price {
                switch (lhs.price, rhs.price) {
                case let (left?, right?) where left != right: return ascending ? left < right : right < left
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            }
            let left = (lhs.record.day, lhs.record.createdAt)
            let right = (rhs.record.day, rhs.record.createdAt)
            return sortOption == .date && ascending ? left < right : right < left
        }
    }

    private func recordLabel(_ row: RecordRow, storeName: String) -> some View {
        // 1行目に店舗名、2行目に日付と右寄せの価格を並べる
        VStack(alignment: .leading, spacing: 1) {
            // 店舗名と日付は小さめのグレーにして、価格を目立たせる
            Text(storeName).font(.caption).foregroundStyle(.secondary).oneLineName()
            HStack(alignment: .firstTextBaseline) {
                Text(RecordDay.label(row.record.day)).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                (row.price.map { yenText($0) } ?? Text(verbatim: "—")).font(.headline).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// グラフで選んだ点の吹き出しの内容と、点の画面上の位置
struct ChartBubble: Equatable {
    struct Entry: Equatable, Identifiable {
        let id: UUID
        let price: Decimal
        let date: String
        let store: String
        let purchased: Bool
    }

    var point: CGPoint
    var entries: [Entry]
    var more: Int
}

/// 一覧全体に重ねて吹き出しを描く。グラフや行の範囲で切れない
struct ChartBubbleLayer: View {
    let bubble: ChartBubble?
    @State private var height: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            if let bubble {
                let frame = geometry.frame(in: .global)
                let point = CGPoint(x: bubble.point.x - frame.minX, y: bubble.point.y - frame.minY)
                // 指で隠れないよう、点から上下に44pt離す。点が画面の中央より上なら下へ、下なら上へ出す
                let gap: CGFloat = 44
                let below = bubble.point.y < screenHeight / 2
                // 店舗名（最大16文字）が縮まずに1行で収まる幅にする
                let width = min(260, geometry.size.width - 16)
                let left = min(max(point.x - width / 2, 8), geometry.size.width - 8 - width)
                let top = below ? point.y + gap : point.y - gap - height
                // 尾は点のある側へ向け、左右に寄せても点を指す
                content(bubble, tail: below ? .top : .bottom, tailX: point.x - left, width: width)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    .offset(x: left, y: top)
            }
        }
        .allowsHitTesting(false)
    }

    private var screenHeight: CGFloat {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.screen.bounds.height ?? 800
    }

    private func content(_ bubble: ChartBubble, tail: VerticalEdge, tailX: CGFloat, width: CGFloat) -> some View {
        let shape = SpeechBubble(tail: tail, tailX: tailX)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(bubble.entries) { entry in
                // 価格／日付／店舗／買いました の順に1行ずつ使い、折り返さない（入りきらないときは文字を縮める）
                VStack(alignment: .leading, spacing: 1) {
                    yenText(entry.price).monospacedDigit().bold()
                    Text(entry.date)
                    Text(entry.store)
                    if entry.purchased {
                        Text("買いました").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            if 0 < bubble.more {
                Text("ほか\(bubble.more)件").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .padding(tail == .top ? .top : .bottom, SpeechBubble.tailHeight)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        // すりガラスはグラフ上で暗く濁るため、不透明な背景にする
        .foregroundStyle(Color.primary)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
        .overlay { shape.stroke(Color.secondary.opacity(0.3), lineWidth: 1) }
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .accessibilityElement(children: .combine)
    }
}

/// 角丸の本体に、上か下へ尖った尾を付けた吹き出しの形
private struct SpeechBubble: Shape {
    static let tailHeight: CGFloat = 8
    let tail: VerticalEdge
    /// 尾の先端の横位置（吹き出しの左端から）。角丸にかからない範囲に収める
    var tailX: CGFloat
    var cornerRadius: CGFloat = 10
    var tailWidth: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        let h = Self.tailHeight
        let body = tail == .top
            ? CGRect(x: rect.minX, y: rect.minY + h, width: rect.width, height: rect.height - h)
            : CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - h)
        let edgeY = tail == .top ? body.minY : body.maxY
        let tipY = tail == .top ? rect.minY : rect.maxY
        let inset = cornerRadius + tailWidth / 2
        let midX = rect.minX + min(max(tailX, inset), rect.width - inset)
        var triangle = Path()
        triangle.move(to: CGPoint(x: midX - tailWidth / 2, y: edgeY))
        triangle.addLine(to: CGPoint(x: midX, y: tipY))
        triangle.addLine(to: CGPoint(x: midX + tailWidth / 2, y: edgeY))
        triangle.closeSubpath()
        // 本体と尾を一つの輪郭にまとめ、枠線が継ぎ目に出ないようにする
        return Path(roundedRect: body, cornerRadius: cornerRadius).union(triangle)
    }
}

private struct PriceHistoryChart: View {
    private enum Period: String, CaseIterable {
        case month = "30日"
        case quarter = "90日"
        case all = "すべて"

        var count: Int? {
            switch self {
            case .month: 30
            case .quarter: 90
            case .all: nil
            }
        }
    }

    private struct DayPrice: Identifiable {
        let id: Int
        let price: Decimal
        let high: Decimal
        var date: Date { RecordDay.date(id) }
        var number: Double { NSDecimalNumber(decimal: price).doubleValue }
        var highNumber: Double { NSDecimalNumber(decimal: high).doubleValue }
    }

    /// 固定期間のグラフで記録ごとに打つ点。底値は青、「買いました」の記録は緑、その他は黒
    private struct RecordPoint: Identifiable {
        enum Kind: Int { case other, purchased, bottom }
        let id: UUID
        let day: Int
        let price: Decimal
        let kind: Kind
        var date: Date { RecordDay.date(day) }
        var number: Double { NSDecimalNumber(decimal: price).doubleValue }

        var fill: Color {
            switch kind {
            case .bottom: PriceHistoryChart.bottomColor
            case .purchased: PriceHistoryChart.purchasedColor
            case .other: PriceHistoryChart.otherColor
            }
        }
    }

    static let bottomColor = Color.blue
    static let purchasedColor = Color.green
    // ダークモードでは背景に溶けないよう白黒を反転する
    static let otherColor = Color.primary

    private enum PriceBand {
        case expensive, buyTime, bottom

        var title: LocalizedStringKey {
            switch self {
            case .expensive: "高い"
            case .bottom: "底値"
            case .buyTime: "買いどき"
            }
        }

        var color: Color {
            switch self {
            case .expensive: .orange
            case .bottom: .blue
            case .buyTime: .green
            }
        }
    }

    let records: [PriceRecord]
    let stores: [Store]
    let basis: PriceBasis
    var fixedWindow: ClosedRange<Int>? = nil
    var buyTimeCeiling: Decimal? = nil
    /// 選んだ点の吹き出しを親の ChartBubbleLayer へ渡す
    var onBubble: (ChartBubble?) -> Void = { _ in }
    @State private var period = Period.quarter
    @State private var storeID: UUID?
    @State private var selectedDate: Date?

    private var filtered: [PriceRecord] {
        // 固定期間の推移では、集計と同じ記録をグラフに使う
        if fixedWindow != nil { return records }
        let today = RecordDay.key(.now)
        let start = period.count.map { RecordDay.offset(today, by: 1 - $0) }
        return records.filter { record in
            let matchesPeriod = start.map { $0 <= record.day && record.day <= today } ?? true
            return matchesPeriod && (storeID == nil || record.storeID == storeID) && record.price(for: basis) != nil
        }
    }

    var body: some View {
        let filtered = filtered
        let points = Dictionary(grouping: filtered, by: \.day).compactMap { day, entries -> DayPrice? in
            let prices = entries.compactMap { $0.price(for: basis) }
            guard let bottom = prices.min() else { return nil }
            let high = fixedWindow == nil ? bottom : prices.max() ?? bottom
            return DayPrice(id: day, price: bottom, high: high)
        }.sorted { $0.id < $1.id }
        let selected = selectedDate.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        let recordPoints = fixedWindow == nil ? [] : recordPoints(filtered)
        let bandBottom = fixedWindow == nil ? nil : points.map(\.price).min()
        let storeIDs = Set(records.filter { $0.price(for: basis) != nil }.map(\.storeID))
        let choices = stores.filter { storeIDs.contains($0.id) }.map(\.choice)
        VStack(alignment: .leading, spacing: 12) {
            if fixedWindow == nil {
                Dropdown(title: "期間", selection: $period, options: Period.allCases) { $0.rawValue }
                AZFlowLayout(spacing: 8, rowSpacing: 6, alignment: .leading) {
                    Chip(title: "全店舗", selected: storeID == nil) { storeID = nil }
                    ForEach(choices) { store in
                        Chip(title: store.label(in: choices), selected: store.id == storeID) { storeID = store.id }
                    }
                }
            }
            if points.isEmpty {
                Text("この期間の価格記録はありません").foregroundStyle(.secondary)
            } else {
                if fixedWindow == nil, let minimum = points.map(\.price).min() {
                    Text("表示中の底値 \(yen(minimum))").font(.headline)
                }
                let domain = xDomain(points)
                let chart = Chart {
                    if fixedWindow != nil {
                        // 日ごとの底値を細い線で結び、記録はすべて点で示す
                        if 1 < points.count {
                            ForEach(points) { point in
                                LineMark(x: .value("日付", point.date), y: .value("税込支払額", point.number))
                                    .foregroundStyle(Color.secondary.opacity(0.5))
                            }
                        }
                        ForEach(recordPoints) { point in
                            let size: CGFloat = selected?.id == point.day ? 12 : 9
                            PointMark(x: .value("日付", point.date), y: .value("税込支払額", point.number))
                                .symbol {
                                    Circle().fill(point.fill)
                                        .frame(width: size, height: size)
                                }
                        }
                    } else {
                        if 1 < points.count {
                            ForEach(points) { point in
                                LineMark(x: .value("日付", point.date), y: .value("税込支払額", point.number))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        ForEach(points) { point in
                            PointMark(x: .value("日付", point.date), y: .value("税込支払額", point.number))
                                .foregroundStyle(Color.accentColor)
                                .symbolSize(selected?.id == point.id ? 85 : 31)
                        }
                    }
                    if let selected {
                        RuleMark(x: .value("選択日", selected.date))
                            .foregroundStyle(Color.secondary.opacity(0.45))
                    }
                }
                // 価格帯は背景だけに描き、グラフの目盛や点の選択に影響させない
                .chartBackground { proxy in
                    if let bandBottom {
                        priceBandBackground(proxy, bottom: bandBottom)
                    }
                }
                .chartXSelection(value: $selectedDate)
                // 吹き出しはグラフや一覧の行で切れないよう、画面全体に重ねた層（ChartBubbleLayer）で描く。
                // ここでは選んだ点の画面上の位置と内容だけを親へ知らせる
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        let request: ChartBubble? = {
                            guard let selected, let anchor = proxy.plotFrame,
                                  let x = proxy.position(forX: selected.date) else { return nil }
                            let plot = geometry[anchor]
                            let y = proxy.position(forY: selected.number) ?? plot.height / 2
                            let origin = geometry.frame(in: .global).origin
                            return bubble(day: selected.id, records: filtered,
                                          at: CGPoint(x: origin.x + plot.minX + x, y: origin.y + plot.minY + y))
                        }()
                        Color.clear
                            .onChange(of: request, initial: true) { _, request in onBubble(request) }
                            .onDisappear { onBubble(nil) }
                    }
                }
                // 横軸の目盛は今日から何日前かで示す
                .chartXAxis {
                    AxisMarks(values: dayTicks(from: domain.lowerBound, to: domain.upperBound).map { RecordDay.date($0) }) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let date = value.as(Date.self) { Text("\(daysAgo(date))") }
                        }
                    }
                }
                // 「日前」は目盛の数字と同じ行に置く（右下の縦軸目盛の列は空いている）
                .overlay(alignment: .bottomTrailing) {
                    Text("日前").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                // 端の点も指でタップしやすいよう、描画領域の内側に余白を取る
                .chartXScale(domain: RecordDay.date(domain.lowerBound)...RecordDay.date(domain.upperBound),
                             range: .plotDimension(padding: 20))
                .chartYAxisLabel("円／\(basis.rawValue)")
                .chartYAxis {
                    AxisMarks {
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)))
                    }
                }
                // 縦軸は0から始めず、記録された価格の範囲に合わせる
                .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: 16))
                .frame(height: 214)
                chart
            }
        }
        .onChange(of: period) { selectedDate = nil }
        .onChange(of: basis) { selectedDate = nil }
        .onChange(of: storeID) { selectedDate = nil }
        .onChange(of: storeIDs) { _, ids in
            if let storeID, !ids.contains(storeID) { self.storeID = nil }
        }
    }

    private func priceBandBackground(_ proxy: ChartProxy, bottom: Decimal) -> some View {
        GeometryReader { geometry in
            // 底値までを青で示し、購入価格の上限から上をオレンジ、その間を緑にする
            if let anchor = proxy.plotFrame,
               let bottomY = proxy.position(forY: NSDecimalNumber(decimal: bottom).doubleValue) {
                let plot = geometry[anchor]
                let bottomStart = min(max(0, bottomY), plot.height)
                VStack(spacing: 0) {
                    if let buyTimeCeiling {
                        // 上限が底値以下なら緑の帯はなく、上限が軸より上なら緑だけを描く
                        let upper = NSDecimalNumber(decimal: max(bottom, buyTimeCeiling)).doubleValue
                        let highEnd = min(max(0, proxy.position(forY: upper) ?? 0), bottomStart)
                        priceBand(.expensive, height: highEnd)
                        priceBand(.buyTime, height: bottomStart - highEnd)
                    } else {
                        Color.clear.frame(height: bottomStart)
                    }
                    priceBand(.bottom, height: plot.height - bottomStart)
                }
                .frame(width: plot.width)
                .position(x: plot.midX, y: plot.midY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func priceBand(_ band: PriceBand, height: CGFloat) -> some View {
        band.color.opacity(band == .bottom ? 0.09 : 0.12)
            .frame(height: height)
            .overlay(alignment: .topLeading) {
                // 帯の上端に左寄せし、細い帯では文字を縮めて隣の帯との重なりを防ぐ
                ViewThatFits(in: .vertical) {
                    Text(band.title).font(.caption2).fixedSize(horizontal: false, vertical: true)
                    Text(band.title).font(.system(size: 8)).fixedSize(horizontal: false, vertical: true)
                    Color.clear
                }
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            }
    }

    /// 横軸の範囲。固定期間はその期間、それ以外は最も古い記録から今日まで（最低2日分の幅）
    private func xDomain(_ points: [DayPrice]) -> ClosedRange<Int> {
        if let fixedWindow { return fixedWindow }
        let today = RecordDay.key(.now)
        let upper = max(today, points.last?.id ?? today)
        return min(points.first?.id ?? today, RecordDay.offset(upper, by: -1))...upper
    }

    /// 今日を0として、きりのよい日数おきに最大5本程度の目盛を置く
    private func dayTicks(from lower: Int, to upper: Int) -> [Int] {
        let today = RecordDay.key(.now)
        let span = max(1, daysAgo(RecordDay.date(lower)))
        let step = [1, 2, 7, 14, 30, 60, 90, 180, 365].first { span / $0 <= 4 } ?? 730
        return stride(from: 0, through: span, by: step)
            .map { RecordDay.offset(today, by: -$0) }
            .filter { lower <= $0 && $0 <= upper }
    }

    private func daysAgo(_ date: Date) -> Int {
        let today = RecordDay.date(RecordDay.key(.now))
        return RecordDay.calendar.dateComponents([.day], from: date, to: today).day ?? 0
    }

    private func bubble(day: Int, records: [PriceRecord], at point: CGPoint) -> ChartBubble {
        // 同じ日の記録は安い順に並べ、多いときは件数だけ添える
        // 型推論が重くならないよう、段階ごとに型を明示する
        let dayRecords: [PriceRecord] = records.filter { $0.day == day }
        var priced: [(record: PriceRecord, price: Decimal)] = []
        for record in dayRecords {
            if let price = record.price(for: basis) { priced.append((record, price)) }
        }
        priced.sort { $0.price < $1.price }
        let date = RecordDay.label(day)
        let entries: [ChartBubble.Entry] = priced.map { item in
            let store: String = stores.first { $0.id == item.record.storeID }?.name ?? "店舗不明"
            return ChartBubble.Entry(id: item.record.id, price: item.price, date: date,
                                     store: store, purchased: item.record.wasPurchased == true)
        }
        // 1件で最大4行使うため、2件までにする
        return ChartBubble(point: point, entries: Array(entries.prefix(2)), more: max(0, entries.count - 2))
    }

    private func recordPoints(_ records: [PriceRecord]) -> [RecordPoint] {
        let priced = records.compactMap { record in record.price(for: basis).map { (record, $0) } }
        let bottom = priced.map(\.1).min()
        // 黒の上に緑、さらに青を重ね、買った記録が底値なら青で示す
        return priced.map { record, price in
            let kind: RecordPoint.Kind = price == bottom ? .bottom : record.wasPurchased == true ? .purchased : .other
            return RecordPoint(id: record.id, day: record.day, price: price, kind: kind)
        }
        .sorted { $0.kind.rawValue < $1.kind.rawValue }
    }
}
