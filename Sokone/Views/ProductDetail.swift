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
        let latest = history.first
        let priorStore = stores.first { $0.id == latest?.storeID && !$0.archived }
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
                                Text(storeName(item.latest.storeID)).font(.headline)
                                PricePair(bottom: item.bottom, latest: item.price,
                                          latestNote: RecordDay.label(item.latest.day))
                            }
                        }
                    }
                }
            } header: {
                Text("店舗別の価格一覧")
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
            if let record = visibleRecords.first(where: { $0.id == id }), record.input != nil {
                PriceEditor(record: record) { EmptyView() }
            } else {
                ContentUnavailableView("入力明細を開けません", systemImage: "exclamationmark.triangle")
                    .navigationTitle("価格記録")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
            }
        case .overview:
            overview
        }
    }

    private var overview: some View {
        let records = visibleRecords
        let basis = comparisonBasis
        let target = basis == .item ? product.target : nil
        let stats = PriceStats.through(RecordDay.key(.now), in: records, basis: basis)
        return Form {
            Section("価格の推移") {
                comparisonBasisPicker
                PriceHistoryChart(records: records, stores: stores, target: target, basis: basis)
            }
            if let latest = records.first(where: { $0.price(for: basis) != nil }), let price = latest.price(for: basis) {
                Section("直近の価格") {
                    PriceComparison(price: price, target: target, stats: PriceStats.before(latest.day, in: records, basis: basis),
                                    basis: basis)
                    Text("\(RecordDay.label(latest.day)) · \(storeName(latest.storeID))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let minimum = stats.minimum {
                Section("過去90日間") {
                    LabeledContent("最安値", value: yen(minimum))
                    if let median = stats.median { LabeledContent("中央値", value: yen(median)) }
                }
            }
            Section("商品情報") {
                if !product.packageLabel.isEmpty { LabeledContent("容量", value: product.packageLabel) }
                if let listPrice = product.listPrice { LabeledContent("定価（税抜）", value: yen(listPrice)) }
                Button { editProduct = true } label: {
                    LabeledContent("買う目安", value: product.target.map { yen($0) } ?? "設定する")
                }
                if product.archived { Label("アーカイブ済み", systemImage: "archivebox") }
                Button("商品を編集", systemImage: "pencil") { editProduct = true }
            }
            if !records.isEmpty {
                Section("記録一覧") {
                    ForEach(records) { record in recordRow(record) }
                }
            }
        }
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
        context.delete(record)
        do {
            try context.save()
            savedRecordsAwaitingQuery.removeValue(forKey: id)
        } catch {
            context.rollback()
            self.error = "価格記録を削除できませんでした"
        }
    }
}

struct PriceComparison: View {
    let price: Decimal
    let target: Int?
    let stats: PriceStats
    var basis: PriceBasis = .item
    var sparkles = false
    var isEstimate = false

    private var isNewBottom: Bool { stats.minimum.map { price < $0 } ?? false }
    private var highlight: Color { Color.accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("税込支払額・\(basis.label)").font(.caption).foregroundStyle(.secondary)
                Text(yen(price)).font(.largeTitle.bold().monospacedDigit())
            }
            if let target {
                let difference = price - Decimal(target)
                VStack(alignment: .leading, spacing: 4) {
                    Text("買う目安 \(yen(target))").font(.caption)
                    if difference <= 0 {
                        Label(difference == 0 ? "買いどき・目安と同額" : "買いどき・目安より\(differenceText(difference))安い",
                              systemImage: "checkmark.circle.fill")
                            .font(.headline).foregroundStyle(highlight)
                    } else {
                        Text("目安より\(differenceText(difference))高い").font(.subheadline)
                    }
                }
            }
            if let bottom = stats.minimum {
                let difference = price - bottom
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

/// 直近90日の底値と直近の価格を横に並べる。文字が大きく入りきらないときは縦に並べる
struct PricePair: View {
    let bottom: Decimal?
    let latest: Decimal?
    var latestNote: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { columns }
            VStack(alignment: .leading, spacing: 8) { columns }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var columns: some View {
        column("直近90日の底値", bottom, note: nil)
        column("直近の価格", latest, note: latestNote)
    }

    private func column(_ title: String, _ value: Decimal?, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.map(yen) ?? "—").font(.headline).monospacedDigit()
            if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
        }
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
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
            Text(store).font(.headline)
            Text(RecordDay.label(record.day) + (record.isDirect ? " · 直接入力" : ""))
                .font(.caption).foregroundStyle(.secondary)
            if let listPrice = record.listPrice { Text("記録時の定価 \(yen(listPrice))（税抜）").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var price: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(yen(record.taxInclusiveUnitPrice))\(1 < record.quantity ? "／点" : "")")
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
        var date: Date { RecordDay.date(id) }
        var number: Double { NSDecimalNumber(decimal: price).doubleValue }
    }

    let records: [PriceRecord]
    let stores: [Store]
    let target: Int?
    let basis: PriceBasis
    @State private var period = Period.quarter
    @State private var storeID: UUID?
    @State private var selectedDate: Date?

    private var filtered: [PriceRecord] {
        let today = RecordDay.key(.now)
        let start = period.count.map { RecordDay.offset(today, by: 1 - $0) }
        return records.filter { record in
            let matchesPeriod = start.map { $0 <= record.day && record.day <= today } ?? true
            return matchesPeriod && (storeID == nil || record.storeID == storeID) && record.price(for: basis) != nil
        }
    }

    var body: some View {
        let filtered = filtered
        let points = Dictionary(grouping: filtered, by: \.day).compactMap { day, entries in
            entries.compactMap { $0.price(for: basis) }.min().map { DayPrice(id: day, price: $0) }
        }.sorted { $0.id < $1.id }
        let selected = selectedDate.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        let storeIDs = Set(records.filter { $0.price(for: basis) != nil }.map(\.storeID))
        let choices = stores.filter { storeIDs.contains($0.id) }.map(\.choice)
        VStack(alignment: .leading, spacing: 12) {
            Dropdown(title: "期間", selection: $period, options: Period.allCases) { $0.rawValue }
            AZFlowLayout(spacing: 8, rowSpacing: 6, alignment: .leading) {
                Chip(title: "全店舗", selected: storeID == nil) { storeID = nil }
                ForEach(choices) { store in
                    Chip(title: store.label(in: choices), selected: store.id == storeID) { storeID = store.id }
                }
            }
            if points.isEmpty {
                Text("この期間の価格記録はありません").foregroundStyle(.secondary)
            } else {
                if let minimum = points.map(\.price).min() {
                    Text("表示中の底値 \(yen(minimum))").font(.headline)
                }
                Chart {
                    if let target {
                        RuleMark(y: .value("買う目安", Double(target)))
                            .foregroundStyle(.orange)
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    }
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
                    if let selected {
                        RuleMark(x: .value("選択日", selected.date))
                            .foregroundStyle(Color.secondary.opacity(0.45))
                    }
                }
                .chartXSelection(value: $selectedDate)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month().day())
                    }
                }
                .chartYAxisLabel("円／\(basis.rawValue)")
                .chartYAxis {
                    AxisMarks {
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)))
                    }
                }
                .frame(height: 214)
                if let target {
                    Label("買う目安 \(yen(target))", systemImage: "line.horizontal.3.decrease")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let selected {
                    Text(RecordDay.label(selected.id)).font(.subheadline.bold())
                    ForEach(filtered.filter { $0.day == selected.id }) { record in
                        RecordSummary(record: record, store: stores.first(where: { $0.id == record.storeID })?.name ?? "店舗不明")
                    }
                }
            }
        }
        .onChange(of: period) { selectedDate = nil }
        .onChange(of: basis) { selectedDate = nil }
        .onChange(of: storeID) { selectedDate = nil }
        .onChange(of: storeIDs) { _, ids in
            if let storeID, !ids.contains(storeID) { self.storeID = nil }
        }
    }
}
