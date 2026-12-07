//
//  価格登録画面
//  店頭の明細を入力し、保存前に底値と買う目安を確認する
//

import SwiftData
import SwiftUI

struct PriceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Product.name) private var products: [Product]
    @Query(sort: \Store.name) private var stores: [Store]
    @Query private var records: [PriceRecord]
    private let record: PriceRecord?
    @State private var productID: UUID?
    @State private var storeID: UUID?
    @State private var date: Date
    @State private var input: PriceInput
    @State private var remember = false
    @State private var error: String?
    @State private var celebrated = false
    @State private var celebration = 0
    @State private var showSparkles = false
    @State private var calculating = false

    init(product: Product? = nil, priorStore: Store? = nil, priorRate: Int? = nil, record: PriceRecord? = nil) {
        self.record = record
        _productID = State(initialValue: record?.productID ?? product?.id)
        _storeID = State(initialValue: record?.storeID ?? priorStore?.id)
        _date = State(initialValue: record.map { RecordDay.date($0.day) } ?? .now)
        var initial = PriceInput()
        if let template = priorStore?.pricing {
            initial.tax = template.tax
            initial.rate = template.rate
            initial.adjustments = template.adjustments
        }
        if let priorRate { initial.rate = priorRate }
        _input = State(initialValue: record?.input ?? initial)
    }

    // 編集前から参照している項目は、アーカイブ後も履歴から開ける
    private var product: Product? {
        products.first { $0.id == productID && (!$0.archived || $0.id == record?.productID) }
    }
    private var store: Store? {
        stores.first { $0.id == storeID && (!$0.archived || $0.id == record?.storeID) }
    }
    private var comparison: PriceStats {
        PriceStats.before(RecordDay.key(date), in: records.filter { $0.productID == productID && $0.id != record?.id })
    }
    private var preview: Result<PriceResult, Error> { Result { try PriceCalculator.calculate(input) } }
    private var hasPrice: Bool { !clean(input.mode == .automatic ? input.price : input.directPrice).isEmpty }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    Section {
                        DatePicker("日付", selection: $date, displayedComponents: .date)
                            .environment(\.calendar, RecordDay.calendar)
                    }
                    CatalogPicker(title: "商品", choices: products.map(\.choice), selected: product?.id,
                                  onSearchFocus: { scroll.scrollTo("商品", anchor: .top) }, onSelect: { productID = $0 }) { request in
                        ProductEditor(product: products.first { $0.id == request.choice?.id }, name: request.name) {
                            request.onSave($0.id)
                        }
                    }
                    CatalogPicker(title: "店舗", choices: stores.map(\.choice), selected: store?.id,
                                  onSearchFocus: { scroll.scrollTo("店舗", anchor: .top) }, onSelect: selectStore) { request in
                        StoreEditor(store: stores.first { $0.id == request.choice?.id }, name: request.name) { request.onSave($0.id) }
                    }
                    Section("価格") {
                        Dropdown(title: "入力方式", selection: $input.mode, options: EntryMode.allCases) { $0.rawValue }
                        NumberField(title: "数量", value: $input.quantity, unit: "点", onConfirm: celebrateIfNeeded)
                        if input.mode == .automatic { automaticFields } else { directFields }
                    }
                    if input.mode == .automatic { adjustmentFields }
                    if hasPrice { resultSection.id("price-result") }
                    if let error { Section { Text(error).foregroundStyle(.red) } }
                }
                .onChange(of: celebration) {
                    // 結果欄が画面外にあっても底値更新を確認できるようにする
                    withAnimation { scroll.scrollTo("price-result", anchor: .center) }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle(record == nil ? "価格を記録" : "価格を編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(product == nil || store == nil || (try? preview.get()) == nil)
                }
            }
            .sensoryFeedback(.success, trigger: celebration)
        }
    }

    private var automaticFields: some View {
        Group {
            Dropdown(title: "売値の単位", selection: $input.bundled, options: [false, true]) { $0 ? "まとめ売りの合計" : "1点あたり" }
            NumberField(title: "売値", value: $input.price, onConfirm: celebrateIfNeeded)
            Dropdown(title: "売値の税区分", selection: Binding(get: { input.tax }, set: changeTax), options: TaxBasis.allCases) { $0.rawValue }
            if input.tax == .excluding {
                Dropdown(title: "消費税率", selection: $input.rate, options: [8, 10, 0]) { "\($0)%" }
            }
        }
    }

    private var directFields: some View {
        Group {
            Dropdown(title: "税込額の区分", selection: $input.directAfterPoints, options: [false, true]) {
                $0 ? "ポイント払い後" : "ポイント払い前"
            }
            NumberField(title: "値引き後の商品別税込額", value: $input.directPrice, onConfirm: celebrateIfNeeded)
            NumberField(title: "ポイント払い", value: $input.directRedeemed, onConfirm: celebrateIfNeeded)
            NumberField(title: "獲得ポイント（円相当）", value: $input.directEarned, onConfirm: celebrateIfNeeded)
            if input.directAfterPoints {
                Text("この商品に使ったポイント払いの金額も入力してください")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var adjustmentFields: some View {
        Section("割引・値引き・ポイント") {
            ForEach($input.adjustments) { $row in
                if row.kind == .fraction {
                    NumberField(title: "\(row.title)の分子", value: $row.input, unit: "", onConfirm: celebrateIfNeeded)
                    NumberField(title: "\(row.title)の分母", value: $row.denominator, unit: "", onConfirm: celebrateIfNeeded)
                } else {
                    NumberField(title: row.title, value: $row.input,
                                unit: row.kind.isRate ? "%" : (row.usesPoints && row.kind.supportsPoints ? "P" : "円"),
                                decimal: row.kind == .percentage, onConfirm: celebrateIfNeeded)
                }
            }
            Menu {
                ForEach(AdjustmentKind.allCases, id: \.self) { kind in
                    Button(kind.rawValue) {
                        let tax: TaxBasis = kind == .pointDiscount ? .including : input.tax
                        input.adjustments.append(Adjustment(kind, tax: tax))
                    }
                }
            } label: {
                Label("項目を追加", systemImage: "plus.circle")
            }
            DisclosureGroup("計算方法", isExpanded: $calculating) {
                ForEach($input.adjustments) { $row in
                    let id = row.id
                    AdjustmentSettings(row: $row) { move(id, by: $0) } onDelete: {
                        input.adjustments.removeAll { $0.id == id }
                    }
                }
            }
            if store != nil { Toggle("次回もこの店舗で使う", isOn: $remember) }
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        switch preview {
        case .success(let value):
            Section("計算結果") {
                PriceComparison(price: value.unitPrice, target: product?.target, stats: comparison, sparkles: showSparkles)
                if 1 < value.quantity { LabeledContent("実質価格の合計（\(value.quantity)点）", value: yen(value.effectiveTotal)) }
                LabeledContent("税込支払額", value: yen(value.total))
                if 0 < value.redeemed { LabeledContent("現金・カードなどで支払う額", value: yen(value.paid)) }
                if value.total < value.earned {
                    Label("獲得ポイントが税込支払額を超えています", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
                DisclosureGroup("明細") {
                    ForEach(value.lines) { line in
                        LabeledContent {
                            Text(yen(line.amount)).monospacedDigit()
                        } label: {
                            Text(line.title)
                            if let basis = line.basis { Text("対象額 \(yen(basis))").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if 0 < value.redeemed { LabeledContent("ポイント払い", value: yen(value.redeemed)) }
                    if 0 < value.earned { LabeledContent("獲得ポイント", value: yen(value.earned)) }
                }
            }
        case .failure(let error):
            Section("計算結果") { Text(error.localizedDescription).foregroundStyle(.red) }
        }
    }

    private func changeTax(_ tax: TaxBasis) {
        let previous = input.tax
        input.tax = tax
        // 基本の割引欄だけ、売値と同じ税区分に追随させる
        for index in input.adjustments.indices {
            let row = input.adjustments[index]
            if row.tax == previous && (row.kind == .percentage || row.kind == .amount) && row.name.isEmpty {
                input.adjustments[index].tax = tax
            }
        }
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = input.adjustments.firstIndex(where: { $0.id == id }) else { return }
        let newIndex = index + offset
        guard input.adjustments.indices.contains(newIndex) else { return }
        input.adjustments.swapAt(index, newIndex)
    }

    private func selectStore(_ id: UUID) {
        // 追加直後に一覧の更新が間に合わない場合も、保存済みの店舗を選べるようにする
        let item = stores.first { $0.id == id }
            ?? (try? context.fetch(FetchDescriptor<Store>(predicate: #Predicate { $0.id == id })))?.first
        guard let item else { return }
        guard item.id != storeID else { return }
        let hadTemplate = store?.pricing != nil
        storeID = item.id
        remember = false
        // 編集中の値引きは保持し、空の記録にだけ店舗の入力欄を適用する
        if record == nil && input.adjustments.allSatisfy({ clean($0.input).isEmpty }) {
            if let template = item.pricing {
                input.adjustments = template.adjustments
                input.tax = template.tax
                input.rate = template.rate
            } else if hadTemplate {
                input.adjustments = PriceInput.standard(for: input.tax)
            }
        }
    }

    private func celebrateIfNeeded() {
        guard !celebrated, let result = try? preview.get(), let bottom = comparison.minimum, result.unitPrice < bottom else { return }
        celebrated = true
        guard !reduceMotion else { return }
        celebration += 1
        withAnimation(.spring(response: 0.34, dampingFraction: 0.43)) { showSparkles = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            withAnimation(.easeOut(duration: 0.25)) { showSparkles = false }
        }
    }

    private func save() {
        guard let product, let store else { return }
        do {
            let result = try preview.get()
            let day = RecordDay.key(date)
            if let record {
                let encodedInput = try JSONEncoder().encode(input.selectedInput)
                let encodedResult = try JSONEncoder().encode(result)
                if record.productID != product.id { record.listPrice = product.listPrice }
                record.productID = product.id
                record.storeID = store.id
                record.day = day
                record.inputData = encodedInput
                record.resultData = encodedResult
                record.quantity = result.quantity
                record.total = result.total
                record.effectiveTotal = result.effectiveTotal
                record.isDirect = input.mode == .direct
                record.calculationVersion = 1
            } else {
                let entry = try PriceRecord(productID: product.id, storeID: store.id, day: day,
                                            listPrice: product.listPrice, input: input, result: result)
                context.insert(entry)
            }
            if remember && input.mode == .automatic {
                store.pricingData = try JSONEncoder().encode(input.storePricing)
            }
            try context.save()
            dismiss()
        } catch {
            context.rollback()
            self.error = "価格を保存できませんでした。\(error.localizedDescription)"
        }
    }
}

private struct AdjustmentSettings: View {
    @Binding var row: Adjustment
    let onMove: (Int) -> Void
    let onDelete: () -> Void

    var body: some View {
        DisclosureGroup(row.title) {
            TextField("店頭での項目名", text: $row.name)
            if row.kind.isReduction {
                Dropdown(title: "値引きの税区分", selection: $row.tax, options: TaxBasis.allCases) { $0.rawValue }
                if row.kind.isRate {
                    Dropdown(title: "割引を掛ける対象", selection: $row.original, options: [false, true]) {
                        $0 ? "元の売値" : "直前の小計"
                    }
                }
                Dropdown(title: "適用単位", selection: $row.perItem, options: [false, true]) { $0 ? "1点ずつ" : "まとめて" }
            }
            if row.kind.supportsPoints {
                Toggle("ポイント数で入力", isOn: $row.usesPoints)
                if row.usesPoints { NumberField(title: "1ポイントの円相当額", value: $row.pointValue, decimal: true) }
            }
            HStack {
                Button("上へ", systemImage: "arrow.up") { onMove(-1) }.buttonStyle(.borderless)
                Button("下へ", systemImage: "arrow.down") { onMove(1) }.buttonStyle(.borderless)
                Spacer()
                Button("削除", role: .destructive, action: onDelete).buttonStyle(.borderless)
            }
        }
    }
}
