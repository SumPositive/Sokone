//
//  商品の価格推移と履歴
//  商品1点分の税込価格を日別・店舗別に比較する
//

import Charts
import SwiftData
import SwiftUI

struct ProductDetail: View {
    // 日付が変わったら画面を開いたままでも更新される「今日」
    @Environment(\.recordToday) private var recordToday
    private enum Page: Hashable {
        case editRecord(UUID)
        case overview
    }

    @Environment(\.modelContext) private var context
    @Query private var records: [PriceRecord]
    @Query(sort: \Store.name) private var stores: [Store]
    let product: Product
    @Binding private var path: NavigationPath
    @State private var overviewHistory = PriceHistoryCache()
    @State private var editProduct = false
    @State private var chartBubble: ChartBubble?
    @State private var deleteCandidate: PriceRecord?
    @State private var showDelete = false
    @State private var error: String?
    @State private var savedRecordsAwaitingQuery: [UUID: PriceRecord] = [:]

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
        let storePrices = storePrices()
        PriceEditor(product: product, priorStore: priorStore, priorRate: priorRate,
                    priorCapacity: PriceRecord.latestPurchasedCapacity(in: history),
                    onRecordSaved: showSavedRecord) {
            Section {
                NavigationLink(value: Page.overview) {
                    Label("価格の推移・商品情報", systemImage: "chart.xyaxis.line")
                }
            }
            Section {
                if storePrices.isEmpty {
                    Text("記録がありません").foregroundStyle(.secondary)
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
                if !storePrices.isEmpty { Text("商品1点分の税込価格") }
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
        .confirmationDialog("この記録を削除しますか？", isPresented: $showDelete, titleVisibility: .visible) {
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

    private func storePrices() -> [(latest: PriceRecord, price: Decimal, bottom: Decimal?)] {
        // しばらく記録していない店舗も見られるよう、全期間の記録から店舗を拾う
        let today = recordToday
        let comparable = visibleRecords.filter { $0.comparablePrice != nil }
        let byStore = Dictionary(grouping: comparable, by: \.storeID)
        // visibleRecords は新しい順なので、各店舗の先頭が直近の記録
        let items: [(latest: PriceRecord, price: Decimal, bottom: Decimal?)] = byStore.values.compactMap { records in
            guard let latest = records.first, let price = latest.comparablePrice else { return nil }
            return (latest, price, PriceStats.through(today, in: records).minimum)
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
        recordRow(record, showsPhoto: true) { RecordSummary(record: record, store: storeName(record.storeID)) }
    }

    private func recordRow<RowLabel: View>(_ record: PriceRecord, showsPhoto: Bool = false,
                                           @ViewBuilder label: @escaping () -> RowLabel) -> some View {
        Group {
            if showsPhoto, !record.photoReferences.isEmpty {
                RecordPhotoAccessoryRow(record: record) {
                    HistoryRecordEditButton(open: { path.append(Page.editRecord(record.id)) }, label: label)
                }
            } else {
                NavigationLink(value: Page.editRecord(record.id), label: label)
            }
        }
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
        let history = overviewHistory.snapshot(for: records)
        let stats = overviewHistory.stats(for: history, endingOn: recordToday, includingDay: true)
        return Form {
            Section {
                PriceHistoryChart(history: history, stores: stores, onBubble: { chartBubble = $0 })
            } header: {
                panelHeading("価格の推移")
            }
            if let latest = history.records.first(where: { history.prices[$0.id] != nil }), let price = history.prices[latest.id] {
                Section {
                    PriceComparison(price: price, stats: overviewHistory.stats(for: history, endingOn: latest.day, includingDay: false))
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
                if product.archived { Label("アーカイブ（非表示）", systemImage: "archivebox") }
                Button("商品を編集", systemImage: "pencil") { editProduct = true }
            } header: {
                panelHeading("商品情報")
            }
            if !records.isEmpty {
                PagedRecordSection(rows: records, top: { EmptyView() }) { record in
                    recordRow(record)
                }
            }
        }
        .overlay { ChartBubbleLayer(bubble: chartBubble) }
        .navigationTitle(product.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .sheet(isPresented: $editProduct) {
            ProductEditor(product: product).opaqueSheetBackground()
        }
        .confirmationDialog("この記録を削除しますか？", isPresented: $showDelete, titleVisibility: .visible) {
            deleteActions
        }
    }

    private func storeName(_ id: UUID) -> String { stores.first(where: { $0.id == id })?.name ?? Store.unknownName }

    private func deleteRecord() {
        guard let record = deleteCandidate else { return }
        let id = record.id
        defer { deleteCandidate = nil }
        do {
            try context.deletePriceRecord(record)
            savedRecordsAwaitingQuery.removeValue(forKey: id)
        } catch {
            self.error = "記録を削除できませんでした"
        }
    }
}

struct PriceComparison: View {
    let price: Decimal
    let stats: PriceStats
    var sparkles = false
    var isEstimate = false

    private var isNewBottom: Bool { stats.minimum.map { price < $0 } ?? false }
    private var highlight: Color { Color.accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("税込支払額").font(.caption).foregroundStyle(.secondary)
                yenText(price).font(.largeTitle.bold().monospacedDigit())
            }
            if let bottom = stats.minimum {
                let difference = price - bottom
                // 比較できる記録があり、底値と同額以下なら買いどきを示す
                if difference <= 0 {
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

// 購入した記録だけ、金額の手前にフォームと同じ丸付きチェックを付ける
private func recordPriceLabel(_ amount: Text, wasPurchased: Bool?, font: Font = .headline) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
        if wasPurchased == true {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("買いました")
        }
        // 金額は折り返さず、1行に収まるまで縮める
        amount.font(font).monospacedDigit().oneLineName()
    }
    .accessibilityElement(children: .combine)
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
        }
    }

    private var price: some View {
        VStack(alignment: .leading, spacing: 4) {
            recordPriceLabel(yenText(record.taxInclusiveUnitPrice) + Text(verbatim: 1 < record.quantity ? "／点" : ""),
                             wasPurchased: record.wasPurchased)
            if 1 < record.quantity {
                Text("合計 \(yen(record.taxInclusiveTotal))（\(record.quantity)点）")
                    .font(.caption).foregroundStyle(.secondary)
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
            .navigationTitle("記録")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
    }
}

// 価格の推移と記録フォームで、同じグラフと操作案内を使う
struct RecentPriceChart: View {
    let history: PriceHistorySnapshot
    let reference: PriceTrendReference
    var comparison: PriceHistoryChart.Comparison? = nil
    let onDaysSelected: ([Int]) -> Void

    var body: some View {
        VStack(spacing: 8) {
            PriceHistoryChart(history: history, stores: [], reference: reference,
                              comparison: comparison, onDaysSelected: onDaysSelected)
            if comparison == nil, !reference.chartRecords.isEmpty {
                // 案内は文字サイズを保ったまま中央揃えの1行にする
                Text("点をタップして詳細表示")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }
}

// 選んだ枠の記録を日付ごとに表示し、呼び出し元で必要な操作を付ける
struct ChartDayDetails<RecordContent: View>: View {
    let days: [Int]
    let history: PriceHistorySnapshot
    let stores: [Store]
    var comparison: PriceHistoryChart.Comparison? = nil
    var comparisonStoreName: String? = nil
    var comparisonMemo: String? = nil
    var comparisonCapacityDetail: String? = nil
    var comparisonPhotos: [RecordPhotoReference] = []
    var onRemoveComparisonPhoto: ((RecordPhotoReference) -> Void)? = nil
    @ViewBuilder let recordContent: (PriceRecord, ChartDayDetailRow) -> RecordContent
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let storeNames = Dictionary(uniqueKeysWithValues: stores.map { ($0.id, $0.name) })
        ForEach(days, id: \.self) { day in
            RecordDateText(date: RecordDay.date(day), monthDayFont: .subheadline)
                .accessibilityAddTraits(.isHeader)
            // 日付を選んだときは、すでに価格順に並べたその日の記録だけを読む
            ForEach(history.recordsByDay[day] ?? []) { record in
                RecordPhotoAccessoryRow(record: record) {
                    recordContent(record, ChartDayDetailRow(
                        title: Text(storeNames[record.storeID] ?? Store.unknownName), memo: record.memo,
                        price: history.prices[record.id], wasPurchased: record.wasPurchased,
                        capacityDetail: record.capacityBreakdown
                    ))
                }
            }
            if let comparison, comparison.day == day {
                // 編集中のメモも保存済みの記録と同じ行で全文表示する
                RecordPhotoAccessoryRow(references: comparisonPhotos, onRemove: onRemoveComparisonPhoto) {
                    ChartDayDetailRow(title: comparisonTitle, memo: comparisonMemo,
                                      price: comparison.price, wasPurchased: comparison.wasPurchased,
                                      capacityDetail: comparisonCapacityDetail)
                }
            }
        }
    }

    private var comparisonTitle: Text {
        // 編集中はほかの記録と同じように店名を表示し、新規入力だけをオレンジで示す
        if let comparisonStoreName { return Text(verbatim: comparisonStoreName) }
        let textColor: Color = colorScheme == .dark ? .orange : Color(red: 0.68, green: 0.30, blue: 0.04)
        return Text("今日の価格").foregroundColor(textColor)
    }
}

struct ChartDayDetailRow: View {
    let title: Text
    let memo: String?
    let price: Decimal?
    let wasPurchased: Bool?
    let capacityDetail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // 店名は折り返さず、1行に収まるまで縮める
                title.lineLimit(1).minimumScaleFactor(0.25).allowsTightening(true)
                Spacer(minLength: 8)
                recordPriceLabel(price.map { yenText($0) } ?? Text(verbatim: "—"),
                                 wasPurchased: wasPurchased, font: .body)
                    .layoutPriority(1)
            }
            // 容量換算を独立した行に置き、金額の行の横幅に影響させない
            if price != nil, let capacityDetail {
                CapacityPriceCaption(text: capacityDetail)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            // メモは店名と価格の下でセルの横幅を使い、改行も含めて全文を表示する
            if let memo, !memo.isEmpty {
                Text(verbatim: memo)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct LatestPurchaseAmountLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (width, sizes) = measure(subviews, proposedWidth: proposal.width)
        let height = sizes.enumerated().reduce(CGFloat.zero) { height, item in
            height + gap(before: item.offset) + item.element.height
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (_, sizes) = measure(subviews, proposedWidth: bounds.width)
        let hasCapacity = 2 < subviews.count
        var y = bounds.minY
        for (index, size) in sizes.enumerated() {
            y += gap(before: index)
            let x = hasCapacity && index != 0 ? bounds.maxX - size.width : bounds.minX
            subviews[index].place(at: CGPoint(x: x, y: y),
                                  proposal: ProposedViewSize(width: size.width, height: nil))
            y += size.height
        }
    }

    private func measure(_ subviews: Subviews, proposedWidth: CGFloat?) -> (CGFloat, [CGSize]) {
        // 見出しと金額だけで横幅を決め、換算はその幅に収める
        let amountProposal = ProposedViewSize(width: proposedWidth, height: nil)
        var sizes = subviews.prefix(2).map { $0.sizeThatFits(amountProposal) }
        let width = sizes.map(\.width).max() ?? 0
        if 2 < subviews.count {
            sizes.append(subviews[2].sizeThatFits(ProposedViewSize(width: width, height: nil)))
        }
        return (width, sizes)
    }

    private func gap(before index: Int) -> CGFloat {
        switch index {
        case 1: 3
        case 2: 1
        default: 0
        }
    }
}

// 商品一覧の金額から開く、最近の価格グラフと全期間の記録
struct PurchasePriceHistory: View {
    // 日付が変わったら画面を開いたままでも更新される「今日」
    @Environment(\.recordToday) private var recordToday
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

    private struct SortSelection: Hashable {
        let option: SortOption
        let ascending: Bool
    }

    private struct SortKey: Equatable {
        let historyID: UUID
        let selection: SortSelection
    }

    private struct RecordDestination: Hashable {
        let id: UUID
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(RecordPlanStore.self) private var plans
    @Query private var records: [PriceRecord]
    @Query(sort: \Store.name) private var stores: [Store]
    @State private var historyCache = PriceHistoryCache()
    @State private var orderedRecordCache = LastComputedValue<SortKey, [RecordRow]>()
    @State private var sortOption: SortOption = .date
    @State private var recordDestination: RecordDestination?
    @State private var selectedChartDays: [Int] = []
    @State private var showingPriceChartHelp = false
    @State private var showingRecordListHelp = false
    @State private var ascending = false
    let product: Product
    let onEditProduct: () -> Void
    let onAddRecord: () -> Void

    init(product: Product, onEditProduct: @escaping () -> Void, onAddRecord: @escaping () -> Void) {
        self.product = product
        self.onEditProduct = onEditProduct
        self.onAddRecord = onAddRecord
        let id = product.id
        _records = Query(filter: #Predicate<PriceRecord> { $0.productID == id },
                         sort: [SortDescriptor(\PriceRecord.day, order: .reverse),
                                SortDescriptor(\PriceRecord.createdAt, order: .reverse)])
    }

    var body: some View {
        // 商品1点分の税込価格で、描画幅に応じた件数の推移を表示する
        let history = historyCache.snapshot(for: records)
        let reference = historyCache.reference(for: history, through: recordToday)
        // 買い値は全履歴から購入済みの最新記録を選ぶ
        let latestPurchase = history.records.first(where: \.hasComparablePurchase)
        let storeNames = Dictionary(uniqueKeysWithValues: stores.map { ($0.id, $0.name) })
        // 全件を並べ替えた結果から、先頭の表示範囲を順に広げる
        let orderedRows = sortedRows(in: history)
        List {
            Section {
                productEditRow
                if !product.archived {
                    // 横幅に合わせて文字だけを縮め、ボタンの文言を1行で表示する。
                    // 特大の文字サイズでも欠けないよう、共通の縮小率（0.5）より小さくまで縮める
                    // 一覧の Label では縮小が効かず「…」で欠けるため、アイコンと文言を自前で並べる
                    Button(action: onAddRecord) {
                        HStack(spacing: 12) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .accessibilityHidden(true)
                            Text("今日の価格を記録する")
                                .lineLimit(1)
                                .minimumScaleFactor(0.25)
                                .allowsTightening(true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    chartSummary(latestPurchase: latestPurchase.flatMap { history.prices[$0.id] },
                                 capacityDetail: latestPurchase?.capacityBreakdown, reference: reference)
                    RecentPriceChart(history: history, reference: reference) {
                        selectedChartDays = $0
                    }
                }
                ChartDayDetails(days: selectedChartDays, history: history, stores: stores) { record, label in
                    HistoryRecordEditButton(open: { recordDestination = RecordDestination(id: record.id) }) { label }
                }
            } header: {
                HStack(spacing: 7) {
                    panelHeading("税込価格")
                    panelHelpButton("税込価格のヘルプ") { showingPriceChartHelp = true }
                }
                .padding(.vertical, -4)
            }
            PagedRecordSection(rows: orderedRows, resetID: AnyHashable(sortSelection),
                               moreTitle: sortOption == .date && !ascending ? "さらに過去を見る" : "続きを見る",
                               countLabel: recordCountLabel, onShowHelp: { showingRecordListHelp = true }, top: {
                if orderedRows.isEmpty {
                    Text("記録がありません").foregroundStyle(.secondary)
                } else {
                    sortButtons
                }
            }) { row in
                recordListRow(row, storeName: storeNames[row.record.storeID] ?? Store.unknownName)
                // 上下の余白を詰めて、一度に多くの記録を見られるようにする
                .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 3, trailing: 20))
            }
        }
        .listStyle(.insetGrouped)
        .sokoneListBackground()
        // 見出しの前後を詰め、行の高さは見出しの文字サイズに合わせる
        .listSectionSpacing(.custom(4))
        .environment(\.defaultMinListHeaderHeight, 0)
        // 見出しの無い最初のパネルは、記録の編集と同じくナビゲーションバーの直下から始める
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationDestination(item: $recordDestination) { destination in
            priceRecordEditor(records.first { $0.id == destination.id })
        }
        .sheet(isPresented: $showingPriceChartHelp) {
            // グラフの見方と買いどきの算出に使う記録の優先順を案内する
            HelpTextSheet(text: """
                **グラフの見方**
                点は税込価格、線は日ごとの最安値です。✓は購入済み。点をタップすると詳細を表示します。

                **買いどきの求め方**
                ① 直近90日の購入価格
                ② 同じ期間の価格記録
                ③ それ以前の価格記録
                最初に記録がある項目から、新しい順に最大5件の中央値を求めます。緑の帯はその価格以下です。
                """)
        }
        .sheet(isPresented: $showingRecordListHelp) {
            // 並べ替えと、利用プランごとの件数表示を案内する
            HelpTextSheet(text: """
                **並べ替え**
                「日付」か「価格」をタップします。同じ項目をもう一度タップすると順序が逆になります。

                **件数と上限**
                見出しの右は、この商品の「現在の件数 / 上限」です。プレミアムは現在の件数だけを表示します。上限に達したら、最も古い記録を新しい記録に入れ替えられます。
                """)
        }
        .navigationTitle("価格の推移")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }

    private var productEditRow: some View {
        let tags = product.tags
        let tagSummary = tags.isEmpty ? nil : String(localized: "タグ \(tags.joined(separator: "、"))")
        let summary = [product.name, product.memo, tagSummary].compactMap { $0 }.joined(separator: "、")

        // タグを含む商品欄全体から商品編集を開く
        return Button(action: onEditProduct) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    ProductSummary(name: product.name, memo: product.memo)
                        .foregroundStyle(Color(uiColor: .label))
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.pencil")
                            .font(.footnote)
                            .foregroundStyle(Color.accentColor)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .accessibilityHidden(true)
                }
                if !tags.isEmpty {
                    // 概要ではタグを小さく表示し、メモのすぐ下に揃える
                    AZFlowLayout(spacing: CompactCatalogSpacing.horizontal, rowSpacing: 3, alignment: .leading) {
                        ForEach(tags.indices, id: \.self) { index in
                            CatalogCapsule(title: tags[index], selected: false, style: .lemon,
                                           horizontalInset: 7, verticalInset: 3, textFont: .footnote)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("商品を編集")
        .accessibilityValue(Text(verbatim: summary))
    }

    private var recordCountLabel: LocalizedStringKey {
        // 追加表示した行数にかかわらず、商品の全記録を数える
        if let limit = plans.plan.recordLimitPerProduct {
            return "\(records.count) / \(limit)件"
        }
        return "\(records.count)件"
    }

    private func chartSummary(latestPurchase: Decimal?, capacityDetail: String?, reference: PriceTrendReference) -> some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        // 購入記録がない場合も見出しと金額欄の高さを保つ
        let latestAmount = latestPurchase.map { yenText($0) } ?? Text(verbatim: " ")
        return Group {
            if let ceiling = reference.buyTimeCeiling {
                // 左右が1行ずつ表示できる、最も大きな共通フォントを使う
                ViewThatFits(in: .horizontal) {
                    pricePairRow(latestAmount: latestAmount, capacityDetail: capacityDetail,
                                 ceiling: ceiling, font: .body, colors: colors)
                    pricePairRow(latestAmount: latestAmount, capacityDetail: capacityDetail,
                                 ceiling: ceiling, font: .subheadline, colors: colors)
                    pricePairRow(latestAmount: latestAmount, capacityDetail: capacityDetail,
                                 ceiling: ceiling, font: .footnote, colors: colors)
                    pricePairRow(latestAmount: latestAmount, capacityDetail: capacityDetail,
                                 ceiling: ceiling, font: .caption2, colors: colors)
                    // どれも入らない大きな文字では、本文の大きさから幅に合わせて縮める
                    pricePairRow(latestAmount: latestAmount, capacityDetail: capacityDetail,
                                 ceiling: ceiling, font: .body, colors: colors, scalesToFit: true)
                }
            } else {
                LatestPurchaseAmountLayout {
                    Text("直近の買い値").font(.caption).foregroundStyle(.secondary).oneLineName()
                    latestAmount.font(.title2.bold()).monospacedDigit().oneLineName()
                    if let capacityDetail { CapacityPriceCaption(text: capacityDetail) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(colors.skyBackground, in: RoundedRectangle(cornerRadius: 12))
    }

    private func pricePairRow(latestAmount: Text, capacityDetail: String?, ceiling: Decimal, font: Font, colors: SokonePalette,
                              scalesToFit: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 8) {
            LatestPurchaseAmountLayout {
                // 見出しは大きな文字でも金額より大きくならないよう、文字サイズの上限を設ける
                Text("直近の買い値").font(.caption).foregroundStyle(.secondary)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge).oneLineName()
                // 共通の金額表示に揃え、小数点と小数部だけを小さくする
                pairAmount(latestAmount, font: font, scalesToFit: scalesToFit)
                if let capacityDetail { CapacityPriceCaption(text: capacityDetail) }
            }
            VStack(alignment: .trailing, spacing: 3) {
                // 算出に使った記録の件数にかかわらず同じ見出しを表示する
                Text("買いどき").font(.caption)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge).oneLineName()
                pairAmount(decimalText(String(localized: "\(yen(ceiling))以下")), font: font, scalesToFit: scalesToFit)
            }
            .foregroundStyle(colors.buyTimeText)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            // 直近の買い値に必要な幅を除き、残りを買いどきに割り当てる
            .frame(maxWidth: .infinity, alignment: .trailing)
            .background(colors.buyTimeBackground, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    @ViewBuilder
    private func pairAmount(_ amount: Text, font: Font, scalesToFit: Bool) -> some View {
        let text = amount.font(font.weight(.semibold)).monospacedDigit().lineLimit(1)
        if scalesToFit {
            text.minimumScaleFactor(0.25).allowsTightening(true)
        } else {
            text.fixedSize(horizontal: true, vertical: false)
        }
    }

    private var sortButtons: some View {
        SortControls(options: SortOption.allCases, selection: sortOption, ascending: ascending,
                     title: { $0.title }) { option in
            // 同じ項目を押すと順序を反転し、項目を変えたときは降順から始める
            ascending = sortOption == option ? !ascending : false
            sortOption = option
        }
    }

    private var sortSelection: SortSelection {
        SortSelection(option: sortOption, ascending: ascending)
    }

    private func sortedRows(in history: PriceHistorySnapshot) -> [RecordRow] {
        // グラフの選択では記録一覧の並べ替えをやり直さない
        let key = SortKey(historyID: history.id, selection: sortSelection)
        return orderedRecordCache.value(for: key) {
            let rows = history.records.map { record in
                RecordRow(record: record, price: history.prices[record.id])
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
    }

    private func recordListRow(_ row: RecordRow, storeName: String) -> some View {
        // 一覧ではメモの改行を空白に置き換え、店名に続けて1行に収める
        let memo = row.record.memo?.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
        let storeAndMemo = memo.isEmpty ? storeName : "\(storeName)　\(memo)"
        let hasPhoto = !row.record.photoReferences.isEmpty
        let photoHitHeight: CGFloat = 28
        let accessoryWidth: CGFloat = 28
        let accessoryInset: CGFloat = 6
        // 換算には入力画面と同じ、保存済みの税込支払総額を使う
        let capacityDetail = row.price == nil ? nil : row.record.capacityBreakdown
        return Button {
            recordDestination = RecordDestination(id: row.id)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    RecordDateText(date: RecordDay.date(row.record.day))
                    Spacer(minLength: 8)
                    // 幅が足りないときは日付より先に金額へ幅を渡す
                    recordPriceLabel(row.price.map { yenText($0) } ?? Text(verbatim: "—"),
                                     wasPurchased: row.record.wasPurchased)
                        .layoutPriority(1)
                }
                // 価格と容量換算の右端を揃え、矢印と写真を右端にまとめる
                .padding(.trailing, accessoryWidth)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: accessoryWidth, alignment: .trailing)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: storeAndMemo)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // 容量換算は店舗名の行に置き、1行目の金額には幅を使わない
                    if let capacityDetail {
                        CapacityPriceCaption(text: capacityDetail).layoutPriority(1)
                    }
                }
                .padding(.trailing, accessoryWidth)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            // 写真ボタンを2行目の下端に揃え、行の高さには加えない
            if hasPhoto {
                RecordPhotoButton(record: row.record, height: photoHitHeight, alignment: .bottomLeading,
                                  leadingInset: accessoryInset)
                    // 操作幅は右のセル余白で確保し、価格欄の幅を譲らない
                    .offset(x: RecordPhotoButton.hitWidth - accessoryWidth)
            }
        }
    }

}

// 行の編集と写真ボタンを別々にタップできるようにする
private struct HistoryRecordEditButton<Label: View>: View {
    let open: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                label().frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// 表示する件数を一覧内に持ち、続きを表示してもグラフを再集計しない
private struct PagedRecordSection<Row: Identifiable, Top: View, RowView: View>: View {
    let rows: [Row]
    var resetID: AnyHashable?
    var moreTitle: LocalizedStringKey = "さらに過去を見る"
    var countLabel: LocalizedStringKey?
    var onShowHelp: (() -> Void)?
    @ViewBuilder let top: () -> Top
    @ViewBuilder let rowContent: (Row) -> RowView
    @State private var requestedCount: Int?
    #if DEBUG
    @AppStorage(RecordListBatch.Size.debugPreferenceKey) private var pageSize: RecordListBatch.Size = .standard
    #else
    private let pageSize: RecordListBatch.Size = .standard
    #endif

    var body: some View {
        let batch = RecordListBatch(requestedCount: requestedCount, recordCount: rows.count, size: pageSize)
        Section {
            top()
            ForEach(rows.prefix(batch.visibleCount), content: rowContent)
            if let nextCount = batch.nextCount {
                // 表示中の行を残したまま、並べ替え順に続きの行を追加する
                Button {
                    requestedCount = nextCount
                } label: {
                    // 件数と操作名をまとめ、幅が足りないときは同じ割合で縮める
                    let count = Text("ここまで\(batch.visibleCount)件").foregroundColor(.secondary)
                    let more = Text(moreTitle).foregroundColor(.accentColor)
                    boundaryLabel(Text("\(count) \(more)")).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if !rows.isEmpty {
                // 全件を表示したときは、末尾に合計件数を示す
                boundaryLabel(Text("全\(batch.visibleCount)件").foregroundColor(.secondary))
            }
        } header: {
            HStack(spacing: 8) {
                panelHeading("記録一覧")
                // ヘルプを用意した画面だけ、件数とは別に見出しのすぐ右へ置く
                if let onShowHelp {
                    panelHelpButton("記録一覧のヘルプ", action: onShowHelp)
                        .padding(.vertical, -4)
                }
                if let countLabel {
                    Spacer(minLength: 0)
                    Text(countLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .oneLineName()
                }
            }
        }
        .onChange(of: resetID) { _, _ in requestedCount = nil }
        .onChange(of: pageSize) { _, _ in requestedCount = nil }
    }

    private func boundaryLabel(_ title: Text) -> some View {
        HStack(spacing: 8) {
            boundaryLine
            title.oneLineName().layoutPriority(1)
            boundaryLine
        }
        .font(.footnote.weight(.semibold))
        .frame(minHeight: 44)
    }

    private var boundaryLine: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.25))
            .frame(height: 1)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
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

struct PriceHistoryChart: View {
    // 日付が変わったら画面を開いたままでも更新される「今日」
    @Environment(\.recordToday) private var recordToday
    struct Comparison: Equatable {
        let day: Int
        let price: Decimal
        let wasPurchased: Bool
    }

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
        var number: Double { NSDecimalNumber(decimal: price).doubleValue }
    }

    // 同じ価格だけが並ぶ記録日をまとめ、最新日を点の識別に使う
    private struct ChartDays {
        var days: [Int]
        var prices: [Decimal: Bool]
        var latestDay: Int { days[0] }
    }

    private struct ChartWidths: Equatable {
        let chart: CGFloat
        let plot: CGFloat
    }

    // 同じ枠・同じ金額の記録は一つの点にまとめる
    private struct RecordPoint: Identifiable {
        struct Key: Hashable {
            let day: Int
            let price: Decimal
        }
        let id: Key
        let purchased: Bool
        let isBottom: Bool
        var day: Int { id.day }
        var price: Decimal { id.price }
        var number: Double { NSDecimalNumber(decimal: price).doubleValue }
    }

    private struct PlotKey: Equatable {
        let historyID: UUID
        let referenceID: UUID?
        let comparison: Comparison?
        let capacity: Int
        let period: Period
        let storeID: UUID?
        let today: Int
    }

    private struct PlotData {
        let groups: [ChartDays]
        let points: [DayPrice]
        let slots: [Int: Double]
        let slotCount: Int
        let displayedDays: [Int: [Int]]
        let recordPoints: [RecordPoint]
        let bandBottom: Decimal?
        let comparableRecords: [PriceRecord]
        let storeIDs: Set<UUID>
    }

    private struct CalendarStoreKey: Equatable {
        struct StoreName: Equatable {
            let id: UUID
            let name: String
            let address: String
        }
        let historyID: UUID
        let stores: [StoreName]
    }

    let history: PriceHistorySnapshot
    let stores: [Store]
    var reference: PriceTrendReference? = nil
    var comparison: Comparison? = nil
    var onDaysSelected: ([Int]) -> Void = { _ in }
    /// 選んだ点の吹き出しを親の ChartBubbleLayer へ渡す
    var onBubble: (ChartBubble?) -> Void = { _ in }
    @Environment(\.colorScheme) private var colorScheme
    @State private var plotCache = LastComputedValue<PlotKey, PlotData>()
    @State private var calendarStoreCache = LastComputedValue<CalendarStoreKey, [CatalogChoice]>()
    @State private var period = Period.quarter
    @State private var storeID: UUID?
    @State private var selectedX: Double?
    @State private var selectedRecentDay: Int?
    @State private var chartWidths = ChartWidths(chart: 0, plot: 0)
    private let recentChartHeight: CGFloat = 196
    private let minimumSlotCount = 10
    private let minimumTapWidth: CGFloat = 24

    private var colors: SokonePalette { SokonePalette(colorScheme: colorScheme) }

    private var showsRecentDays: Bool { reference != nil }

    private func plotData(today: Int, capacity: Int) -> PlotData {
        // 点の選択では日別の集計と描画位置を作り直さない
        let key = PlotKey(historyID: history.id, referenceID: reference?.id, comparison: comparison,
                          capacity: capacity, period: period, storeID: storeID, today: today)
        return plotCache.value(for: key) {
            let comparable = showsRecentDays ? [] : history.records.filter { history.prices[$0.id] != nil }
            let start = period.count.map { RecordDay.offset(today, by: 1 - $0) }
            let filtered = reference?.chartRecords ?? comparable.filter { record in
                let inPeriod = start.map { $0 <= record.day && record.day <= today } ?? true
                return inPeriod && (storeID == nil || record.storeID == storeID)
            }
            let groups = showsRecentDays ? Array(groupedRecordDays(in: filtered).prefix(capacity).reversed()) : []
            let points = showsRecentDays ? groups.compactMap { group -> DayPrice? in
                // 比較日は入力中の価格までつなぎ、ほかの日は日ごとの底値を使う
                if let comparison, comparison.day == group.latestDay {
                    return DayPrice(id: group.latestDay, price: comparison.price)
                }
                return group.prices.keys.min().map { DayPrice(id: group.latestDay, price: $0) }
            } : calendarPoints(in: filtered)
            let slotCount = max(minimumSlotCount, groups.count)
            let firstSlot = slotCount - groups.count
            let slots = Dictionary(uniqueKeysWithValues: groups.enumerated().map {
                ($0.element.latestDay, Double(firstSlot + $0.offset) + 0.5)
            })
            return PlotData(groups: groups, points: points, slots: slots, slotCount: slotCount,
                            displayedDays: Dictionary(uniqueKeysWithValues: groups.map { ($0.latestDay, $0.days) }),
                            recordPoints: recordPoints(in: groups), bandBottom: showsRecentDays ? points.map(\.price).min() : nil,
                            comparableRecords: comparable, storeIDs: Set(comparable.map(\.storeID)))
        }
    }

    var body: some View {
        let capacity = max(minimumSlotCount, Int(chartWidths.plot / minimumTapWidth))
        let plot = plotData(today: recordToday, capacity: capacity)
        let points = plot.points
        let position: (Int) -> Double = { day in
            plot.slots[day] ?? RecordDay.date(day).timeIntervalSinceReferenceDate
        }
        let selectedGroup = plot.groups.first { $0.latestDay == selectedRecentDay }
        let selected = showsRecentDays ? points.first { $0.id == selectedGroup?.latestDay } : selectedX.flatMap { x in
            points.min { abs(position($0.id) - x) < abs(position($1.id) - x) }
        }
        VStack(alignment: .leading, spacing: 12) {
            if !showsRecentDays {
                calendarFilters(storeIDs: plot.storeIDs, records: plot.comparableRecords)
            }
            if points.isEmpty {
                Text("この期間の記録はありません").foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.25).allowsTightening(true)
            } else {
                if !showsRecentDays, let minimum = points.map(\.price).min() {
                    Text("表示中の底値 \(yen(minimum))").font(.headline)
                }
                let calendarDomain = xDomain(points)
                let domain = showsRecentDays ? 0...Double(plot.slotCount)
                    : position(calendarDomain.lowerBound)...position(calendarDomain.upperBound)
                let chart = Chart {
                    if let comparisonPrice = comparison?.price {
                        // 入力した価格はオレンジの横線で示し、価格名は読み上げに使う
                        RuleMark(y: .value("今日の価格", NSDecimalNumber(decimal: comparisonPrice).doubleValue))
                            .foregroundStyle(Color.orange)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                            .accessibilityLabel(Text("今日の価格"))
                            .accessibilityValue(yen(comparisonPrice))
                    }
                    if let selected {
                        // 選んだ日の縦線を価格の点より後ろに描く
                        RuleMark(x: .value("選択日", position(selected.id)))
                            .foregroundStyle(showsRecentDays ? Color.orange : Color.secondary.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: showsRecentDays ? 1.5 : 1))
                    }
                    if showsRecentDays {
                        recentMarks(points: points, records: plot.recordPoints, displayedDays: plot.displayedDays,
                                    selectedDay: selected?.id, position: position)
                    } else {
                        calendarMarks(points: points, selectedDay: selected?.id, position: position)
                    }
                }
                // 価格帯は背景だけに描き、グラフの目盛や点の選択に影響させない
                .chartBackground { proxy in
                    if let bandBottom = plot.bandBottom {
                        priceBandBackground(proxy, bottom: bandBottom)
                    }
                }
                .chartXAxis {
                    if !showsRecentDays {
                        xAxis(calendarDomain: calendarDomain)
                    }
                }
                .chartXAxis(showsRecentDays ? .hidden : .automatic)
                // 「日前」は目盛の数字と同じ行に置く（右下の縦軸目盛の列は空いている）
                .overlay(alignment: .bottomTrailing) {
                    if !showsRecentDays {
                        Text("日前").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                // 端の点も指でタップしやすいよう、描画領域の内側に余白を取る
                .chartXScale(domain: domain, range: .plotDimension(padding: showsRecentDays ? 0 : 20))
                .chartYAxis {
                    // 価格の推移と記録画面は、同じ間隔の決め方で目盛を表示する
                    AxisMarks(values: .automatic(desiredCount: showsRecentDays ? 4 : nil)) {
                        if showsRecentDays {
                            AxisGridLine().foregroundStyle(Color.secondary.opacity(0.25))
                        } else {
                            AxisGridLine()
                        }
                        AxisTick()
                        AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)))
                    }
                }
                // 縦軸は0から始めず、記録された価格の範囲に合わせる
                .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: 16))
                interactiveChart(chart, selected: selected, position: position,
                                 recentDays: plot.groups.map(\.latestDay), slotCount: plot.slotCount)
            }
        }
        .onChange(of: selectedGroup?.days, initial: true) { _, days in
            if showsRecentDays { onDaysSelected(days ?? []) }
        }
        .onChange(of: period) { selectedX = nil }
        .onChange(of: storeID) { selectedX = nil }
        .onChange(of: comparison?.day) { selectedRecentDay = nil }
        .onChange(of: points.map(\.id)) { selectedX = nil }
        .onChange(of: plot.storeIDs) { _, ids in
            if let storeID, !ids.contains(storeID) { self.storeID = nil }
        }
    }

    @ViewBuilder
    private func calendarFilters(storeIDs: Set<UUID>, records: [PriceRecord]) -> some View {
        // 期間グラフの点を選んでも、店舗候補の件数や順序は再計算しない
        let key = CalendarStoreKey(historyID: history.id, stores: stores.map {
            CalendarStoreKey.StoreName(id: $0.id, name: $0.name, address: $0.address)
        })
        let choices = calendarStoreCache.value(for: key) {
            let matchingStores = stores.filter { storeIDs.contains($0.id) }
            let sortedChoices = Store.choicesByReferenceCount(matchingStores, records: records)
            return storeIDs.contains(Store.unknownID) ? [Store.unknownChoice] + sortedChoices : sortedChoices
        }
        Dropdown(title: "期間", selection: $period, options: Period.allCases) { $0.rawValue }
        AZFlowLayout(spacing: 8, rowSpacing: 6, alignment: .leading) {
            Chip(title: "全店舗", selected: storeID == nil) { storeID = nil }
            ForEach(choices) { store in
                Chip(title: store.label(in: choices), selected: store.id == storeID) { storeID = store.id }
            }
        }
    }

    @ChartContentBuilder
    private func recentMarks(points: [DayPrice], records: [RecordPoint], displayedDays: [Int: [Int]],
                             selectedDay: Int?, position: @escaping (Int) -> Double) -> some ChartContent {
        // 日ごとの底値をなめらかにつなぎ、同じ日の各価格を点で示す
        if 1 < points.count {
            ForEach(points) { point in
                LineMark(x: .value("日付", position(point.id)), y: .value("税込支払額", point.number))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Color.accentColor)
            }
        }
        ForEach(records) { point in
            let label: Text = matchesComparison(point) ? Text("今日の価格の点")
                : chartDateLabel(displayedDays[point.day] ?? [point.day])
            let price = yen(point.price)
            let value = point.purchased ? String(localized: "\(price)、買いました") : price
            PointMark(x: .value("日付", position(point.day)), y: .value("税込支払額", point.number))
                .symbol { recordSymbol(point, selected: selectedDay == point.day) }
                .accessibilityLabel(label)
                .accessibilityValue(value)
        }
    }

    @ChartContentBuilder
    private func calendarMarks(points: [DayPrice], selectedDay: Int?,
                               position: @escaping (Int) -> Double) -> some ChartContent {
        // 期間指定のグラフは、各日の価格を直線でつなぐ
        if 1 < points.count {
            ForEach(points) { point in
                LineMark(x: .value("日付", position(point.id)), y: .value("税込支払額", point.number))
                    .foregroundStyle(Color.accentColor)
            }
        }
        ForEach(points) { point in
            PointMark(x: .value("日付", position(point.id)), y: .value("税込支払額", point.number))
                .foregroundStyle(Color.accentColor)
                .symbolSize(selectedDay == point.id ? 85 : 31)
                .accessibilityLabel(RecordDay.label(point.id))
                .accessibilityValue(yen(point.price))
        }
    }

    @AxisContentBuilder
    private func xAxis(calendarDomain: ClosedRange<Int>) -> some AxisContent {
        let ticks = dayTicks(from: calendarDomain.lowerBound, to: calendarDomain.upperBound)
        AxisMarks(values: ticks.map { RecordDay.date($0).timeIntervalSinceReferenceDate }) { value in
            AxisGridLine()
            AxisValueLabel {
                if let x = value.as(Double.self) { Text("\(daysAgo(Date(timeIntervalSinceReferenceDate: x)))") }
            }
        }
    }

    @ViewBuilder
    private func interactiveChart<Content: View>(_ chart: Content, selected: DayPrice?,
                                                 position: @escaping (Int) -> Double,
                                                 recentDays: [Int], slotCount: Int) -> some View {
        if showsRecentDays {
            // 実際の描画幅を測り、点が重なっても枠全体で関連する記録を開けるようにする
            chart.chartOverlay { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let plot = geometry[anchor]
                        Color.clear.contentShape(Rectangle())
                            .frame(width: plot.width, height: plot.height)
                            .onChange(of: ChartWidths(chart: geometry.size.width, plot: plot.width), initial: true) { _, widths in
                                guard 0 < widths.plot else { return }
                                // 全体幅が同じ間は狭い方の実測値を使い、目盛の桁が変わっても枠数が往復しないようにする
                                if widths.chart != chartWidths.chart || widths.plot < chartWidths.plot {
                                    chartWidths = widths
                                }
                            }
                            .gesture(SpatialTapGesture().onEnded { gesture in
                                guard let x = proxy.value(atX: gesture.location.x, as: Double.self) else { return }
                                let tappedSlot = min(slotCount - 1, Int(x.rounded(.down)))
                                let index = tappedSlot - (slotCount - recentDays.count)
                                let day = recentDays.indices.contains(index) ? recentDays[index] : nil
                                selectedRecentDay = selectedRecentDay == day ? nil : day
                            })
                            .position(x: plot.midX, y: plot.midY)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: recentChartHeight)
            .background(colors.chartBackground)
        } else {
            // 期間や店舗を指定するグラフでは既存の吹き出しで詳細を表示する
            chart.chartYAxisLabel("円")
                .chartXSelection(value: $selectedX)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        let request: ChartBubble? = {
                            guard let selected, let anchor = proxy.plotFrame,
                                  let x = proxy.position(forX: position(selected.id)) else { return nil }
                            let plot = geometry[anchor]
                            let y = proxy.position(forY: selected.number) ?? plot.height / 2
                            let origin = geometry.frame(in: .global).origin
                            return bubble(day: selected.id,
                                          at: CGPoint(x: origin.x + plot.minX + x, y: origin.y + plot.minY + y))
                        }()
                        Color.clear
                            .onChange(of: request, initial: true) { _, request in onBubble(request) }
                            .onDisappear { onBubble(nil) }
                    }
                }
                .frame(height: 214)
        }
    }

    private func priceBandBackground(_ proxy: ChartProxy, bottom: Decimal) -> some View {
        GeometryReader { geometry in
            // ミント色はグラフ下端で濃く、買いどき上限に向かうほど薄くする
            if let ceiling = reference?.buyTimeCeiling, let anchor = proxy.plotFrame {
                let plot = geometry[anchor]
                let ceilingY = proxy.position(forY: NSDecimalNumber(decimal: ceiling).doubleValue)
                let upper = min(max(0, ceilingY ?? (ceiling < bottom ? plot.height : 0)), plot.height)
                Rectangle()
                    .fill(LinearGradient(colors: [colors.buyTimeBackground.opacity(0.25), colors.buyTimeBackground],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: plot.width, height: plot.height - upper)
                    .position(x: plot.midX, y: plot.minY + (upper + plot.height) / 2)
                if let ceilingY, 0 <= ceilingY, ceilingY <= plot.height {
                    Path { path in
                        path.move(to: CGPoint(x: plot.minX, y: plot.minY + ceilingY))
                        path.addLine(to: CGPoint(x: plot.maxX, y: plot.minY + ceilingY))
                    }
                    .stroke(colors.buyTimeText.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func recordSymbol(_ point: RecordPoint, selected: Bool) -> some View {
        let isComparison = matchesComparison(point)
        if point.purchased {
            // 入力中の購入済みの点は、白いチェックが見える濃いオレンジで塗る
            let fill = isComparison ? Color(red: 0.70, green: 0.28, blue: 0.02) : Color.blue
            Circle()
                .fill(fill)
                .frame(width: selected ? 16 : 14, height: selected ? 16 : 14)
                .overlay {
                    if selected { Circle().strokeBorder(.orange, lineWidth: 2) }
                }
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)
                }
        } else if isComparison {
            // 入力中の価格の点は横線と同じオレンジに揃える
            Circle()
                .fill(colors.chartBackground)
                .overlay { Circle().strokeBorder(Color.orange, lineWidth: 2) }
                .frame(width: 12, height: 12)
        } else {
            let size: CGFloat = selected ? 12 : (point.isBottom ? 11 : 8)
            let outline: Color = selected ? .orange : .accentColor
            Circle()
                .fill(colors.chartBackground)
                .overlay { Circle().strokeBorder(outline, lineWidth: 2) }
                .frame(width: size, height: size)
        }
    }

    private func matchesComparison(_ point: RecordPoint) -> Bool {
        guard let comparison else { return false }
        return point.day == comparison.day && point.price == comparison.price
    }

    /// 日数で表示するグラフでは、最も古い記録から今日までを使う
    private func xDomain(_ points: [DayPrice]) -> ClosedRange<Int> {
        let today = recordToday
        let upper = max(today, points.last?.id ?? today)
        return min(points.first?.id ?? today, RecordDay.offset(upper, by: -1))...upper
    }

    /// 今日を0として、きりのよい日数おきに最大5本程度の目盛を置く
    private func dayTicks(from lower: Int, to upper: Int) -> [Int] {
        let today = recordToday
        let span = max(1, daysAgo(RecordDay.date(lower)))
        let step = [1, 2, 7, 14, 30, 60, 90, 180, 365].first { span / $0 <= 4 } ?? 730
        return stride(from: 0, through: span, by: step)
            .map { RecordDay.offset(today, by: -$0) }
            .filter { lower <= $0 && $0 <= upper }
    }

    private func daysAgo(_ date: Date) -> Int {
        let today = RecordDay.date(recordToday)
        return RecordDay.calendar.dateComponents([.day], from: date, to: today).day ?? 0
    }

    private func bubble(day: Int, at point: CGPoint) -> ChartBubble {
        // 日別に価格順で集計した記録から、選んだ店舗の分だけ取り出す
        let dayRecords = (history.recordsByDay[day] ?? []).filter {
            (storeID == nil || $0.storeID == storeID) && history.prices[$0.id] != nil
        }
        let date = RecordDay.label(day)
        let entries: [ChartBubble.Entry] = dayRecords.prefix(2).compactMap { record in
            guard let price = history.prices[record.id] else { return nil }
            let store = stores.first { $0.id == record.storeID }?.name ?? Store.unknownName
            return ChartBubble.Entry(id: record.id, price: price, date: date,
                                     store: store, purchased: record.wasPurchased == true)
        }
        // 1件で最大4行使うため、2件までにする
        return ChartBubble(point: point, entries: entries, more: max(0, dayRecords.count - 2))
    }

    private func calendarPoints(in records: [PriceRecord]) -> [DayPrice] {
        Dictionary(grouping: records, by: \.day).compactMap { day, entries in
            entries.compactMap { history.prices[$0.id] }.min().map { DayPrice(id: day, price: $0) }
        }.sorted { $0.id < $1.id }
    }

    private func groupedRecordDays(in records: [PriceRecord]) -> [ChartDays] {
        var pricesByDay: [Int: [Decimal: Bool]] = [:]
        for record in records {
            guard let price = history.prices[record.id] else { continue }
            pricesByDay[record.day, default: [:]][price, default: false] =
                pricesByDay[record.day]?[price] == true || record.wasPurchased == true
        }
        if let comparison {
            // 同じ日の同額は1点にまとめ、入力中の購入状態を点に反映する
            pricesByDay[comparison.day, default: [:]][comparison.price] = comparison.wasPurchased
        }
        var groups: [ChartDays] = []
        for day in pricesByDay.keys.sorted(by: { $1 < $0 }) {
            guard let prices = pricesByDay[day] else { continue }
            // 比較日は同額が続いても独立させ、入力した日の位置を保つ
            if let last = groups.indices.last,
               day != comparison?.day, groups[last].latestDay != comparison?.day,
               Set(groups[last].prices.keys) == Set(prices.keys) {
                groups[last].days.append(day)
                groups[last].prices.merge(prices) { $0 || $1 }
            } else {
                groups.append(ChartDays(days: [day], prices: prices))
            }
        }
        return groups
    }

    private func chartDateLabel(_ days: [Int]) -> Text {
        guard let newest = days.first, let oldest = days.last else { return Text("") }
        return newest == oldest ? Text(RecordDay.label(newest))
            : Text("\(RecordDay.label(oldest))〜\(RecordDay.label(newest))")
    }

    private func recordPoints(in groups: [ChartDays]) -> [RecordPoint] {
        let bottom = groups.compactMap { $0.prices.keys.min() }.min()
        return groups.flatMap { group in
            group.prices.keys.sorted().map { price in
                RecordPoint(id: .init(day: group.latestDay, price: price),
                            purchased: group.prices[price] == true, isBottom: price == bottom)
            }
        }
    }
}
