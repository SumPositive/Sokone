//
//  商品の価格推移と履歴
//  1点あたりの実質価格を日別・店舗別に比較する
//

import Charts
import SwiftData
import SwiftUI

struct ProductDetail: View {
    @Environment(\.modelContext) private var context
    @Query private var records: [PriceRecord]
    @Query(sort: \Store.name) private var stores: [Store]
    let product: Product
    @State private var editProduct = false
    @State private var newRecord = false
    @State private var editRecord: PriceRecord?
    @State private var deleteCandidate: PriceRecord?
    @State private var showDelete = false
    @State private var error: String?

    init(product: Product) {
        self.product = product
        let productID = product.id
        _records = Query(filter: #Predicate<PriceRecord> { $0.productID == productID },
                         sort: [SortDescriptor(\PriceRecord.day, order: .reverse),
                                SortDescriptor(\PriceRecord.createdAt, order: .reverse)])
    }

    var body: some View {
        let today = RecordDay.key(.now)
        let start = RecordDay.offset(today, by: -89)
        let stats = PriceStats(records.filter { start <= $0.day && $0.day <= today })
        Form {
            Section("商品情報") {
                if !product.packageLabel.isEmpty { LabeledContent("容量", value: product.packageLabel) }
                if let listPrice = product.listPrice { LabeledContent("定価（税抜）", value: yen(listPrice)) }
                Button { editProduct = true } label: {
                    LabeledContent("買う目安", value: product.target.map { yen($0) } ?? "設定する")
                }
                if product.archived { Label("アーカイブ済み", systemImage: "archivebox") }
            }
            if let latest = records.first {
                Section("直近の価格") {
                    PriceComparison(price: latest.unitPrice, target: product.target, stats: PriceStats.before(latest.day, in: records))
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
            Section("価格の推移") {
                PriceHistoryChart(records: records, stores: stores, target: product.target)
            }
            Section("履歴") {
                if records.isEmpty { Text("価格を記録すると、ここに履歴が表示されます").foregroundStyle(.secondary) }
                ForEach(records) { record in
                    Button {
                        editRecord = record
                    } label: {
                        RecordSummary(record: record, store: storeName(record.storeID))
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("削除", role: .destructive) {
                            deleteCandidate = record
                            showDelete = true
                        }
                    }
                    .contextMenu {
                        Button("編集", systemImage: "pencil") { editRecord = record }
                        Button(role: .destructive) {
                            deleteCandidate = record
                            showDelete = true
                        } label: {
                            Label("削除", systemImage: "trash")
                        }
                    }
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(product.name)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("商品を編集", systemImage: "pencil") { editProduct = true }
                if !product.archived { Button("価格を記録", systemImage: "plus") { newRecord = true } }
            }
        }
        .sheet(isPresented: $editProduct) { ProductEditor(product: product) }
        .sheet(isPresented: $newRecord) {
            let latest = records.first
            let store = stores.first { $0.id == latest?.storeID && !$0.archived }
            PriceEditor(product: product, priorStore: store, priorRate: latest?.input?.rate)
        }
        .sheet(item: $editRecord) { record in
            if record.input != nil {
                PriceEditor(record: record)
            } else {
                ContentUnavailableView("入力明細を開けません", systemImage: "exclamationmark.triangle")
            }
        }
        .confirmationDialog("この価格記録を削除しますか？", isPresented: $showDelete, titleVisibility: .visible) {
            Button("削除", role: .destructive, action: deleteRecord)
            Button("キャンセル", role: .cancel) { deleteCandidate = nil }
        }
    }

    private func storeName(_ id: UUID) -> String { stores.first(where: { $0.id == id })?.name ?? "店舗不明" }

    private func deleteRecord() {
        guard let record = deleteCandidate else { return }
        defer { deleteCandidate = nil }
        context.delete(record)
        do { try context.save() } catch {
            context.rollback()
            self.error = "価格記録を削除できませんでした"
        }
    }
}

struct PriceComparison: View {
    let price: Decimal
    let target: Int?
    let stats: PriceStats
    var sparkles = false

    private var isNewBottom: Bool { stats.minimum.map { price < $0 } ?? false }
    private var highlight: Color { Color.accentColor }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("実質価格・1点あたり").font(.caption).foregroundStyle(.secondary)
                Text(yen(price)).font(.largeTitle.bold().monospacedDigit())
            }
            if let target {
                let difference = price - Decimal(target)
                VStack(alignment: .leading, spacing: 4) {
                    Text("買う目安 \(yen(target))").font(.caption)
                    if difference <= 0 {
                        Label(difference == 0 ? "買いどき・目安と同額" : "買いどき・目安より\(yen(-difference))安い",
                              systemImage: "checkmark.circle.fill")
                            .font(.headline).foregroundStyle(highlight)
                    } else {
                        Text("目安より\(yen(difference))高い").font(.subheadline)
                    }
                }
            }
            if let bottom = stats.minimum {
                let difference = price - bottom
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(difference == 0 ? "底値と同額" : "\(yen(abs(difference)))\(isNewBottom ? "安い" : "高い")")
                            .font(.title.bold().monospacedDigit())
                        if isNewBottom {
                            Label("底値更新", systemImage: sparkles ? "sparkles" : "arrow.down")
                                .font(.caption.bold())
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(highlight.opacity(0.18), in: Capsule())
                                .rotationEffect(.degrees(sparkles ? -8 : 0))
                        }
                    }
                    .foregroundStyle(difference <= 0 ? highlight : Color.primary)
                    .scaleEffect(sparkles && isNewBottom ? 1.1 : 1, anchor: .leading)
                    Text("記録日前の90日間の底値 \(yen(bottom))").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("比較できる記録がありません").font(.caption).foregroundStyle(.secondary)
            }
            if let median = stats.median {
                let difference = price - median
                let percent = 0 < median ? (abs(difference) / median).formatted(.percent.precision(.fractionLength(0...1))) : nil
                let signed = difference == 0 ? "同額" : "\(yen(abs(difference)))\(difference < 0 ? "安い" : "高い")"
                Text("普段の価格 \(yen(median)) · \(signed)\(percent.map { "（\($0)）" } ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(highlight.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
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
            Text(store).font(.headline)
            Text(RecordDay.label(record.day) + (record.isDirect ? " · 直接入力" : ""))
                .font(.caption).foregroundStyle(.secondary)
            if let listPrice = record.listPrice { Text("記録時の定価 \(yen(listPrice))（税抜）").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var price: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("実質 \(yen(record.unitPrice))\(1 < record.quantity ? "／点" : "")").font(.headline).monospacedDigit()
            Text("税込 \(yen(record.total))\(1 < record.quantity ? "（\(record.quantity)点）" : "")")
                .font(.caption).foregroundStyle(.secondary)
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
    @State private var period = Period.quarter
    @State private var storeID: UUID?
    @State private var selectedDate: Date?

    private var filtered: [PriceRecord] {
        let today = RecordDay.key(.now)
        let start = period.count.map { RecordDay.offset(today, by: 1 - $0) }
        return records.filter { record in
            let matchesPeriod = start.map { $0 <= record.day && record.day <= today } ?? true
            return matchesPeriod && (storeID == nil || record.storeID == storeID)
        }
    }

    var body: some View {
        let filtered = filtered
        let points = Dictionary(grouping: filtered, by: \.day).compactMap { day, entries in
            entries.map(\.unitPrice).min().map { DayPrice(id: day, price: $0) }
        }.sorted { $0.id < $1.id }
        let selected = selectedDate.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        let storeIDs = Set(records.map(\.storeID))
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
                            LineMark(x: .value("日付", point.date), y: .value("実質価格", point.number))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    ForEach(points) { point in
                        PointMark(x: .value("日付", point.date), y: .value("実質価格", point.number))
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
                .chartYAxisLabel("円／点")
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
        .onChange(of: storeID) { selectedDate = nil }
        .onChange(of: storeIDs) { _, ids in
            if let storeID, !ids.contains(storeID) { self.storeID = nil }
        }
    }
}
