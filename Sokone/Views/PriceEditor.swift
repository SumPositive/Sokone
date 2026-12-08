//
//  店頭価格の比較と記録編集
//  仮入力と保存済み記録の編集で同じ価格計算を使う
//

import SwiftData
import SwiftUI

struct PriceEditor<AdditionalContent: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Product.name) private var products: [Product]
    @Query(sort: \Store.name) private var stores: [Store]
    @Query private var records: [PriceRecord]
    private let newProduct: Product?
    private let record: PriceRecord?
    private let comparisonBasis: PriceBasis
    private let onRecordSaved: (PriceRecord) -> Void
    private let additionalContent: () -> AdditionalContent
    @State private var productID: UUID?
    @State private var storeID: UUID?
    @State private var date: Date
    @State private var input: PriceInput
    @State private var error: String?
    @State private var celebrated = false
    @State private var celebration = 0
    @State private var showSparkles = false
    @State private var calculating = false
    @State private var showingOptions = false
    @State private var preparingRecord = false
    @State private var didSave = false
    @State private var calculationVersion: Int

    init(product: Product? = nil, priorStore: Store? = nil, priorRate: Int? = nil, record: PriceRecord? = nil,
         comparisonBasis: PriceBasis = .item,
         onRecordSaved: @escaping (PriceRecord) -> Void = { _ in },
         @ViewBuilder additionalContent: @escaping () -> AdditionalContent) {
        newProduct = record == nil ? product : nil
        self.record = record
        self.comparisonBasis = comparisonBasis
        self.onRecordSaved = onRecordSaved
        self.additionalContent = additionalContent
        _productID = State(initialValue: record?.productID ?? product?.id)
        _storeID = State(initialValue: record?.storeID ?? priorStore?.id)
        _date = State(initialValue: record.map { RecordDay.date($0.day) } ?? .now)
        _calculationVersion = State(initialValue: record?.calculationVersion ?? PriceCalculator.currentVersion)
        if record == nil, let product {
            // 一覧から開いたときは、選んだ商品の履歴だけを読み込む
            let id = product.id
            _records = Query(filter: #Predicate<PriceRecord> { $0.productID == id })
        }
        var initial = PriceInput()
        initial.content = product?.priceContent
        if let template = priorStore?.pricing {
            initial.adjustments = template.currentAdjustments
        }
        // 保存済みの税率がない商品では、その商品の直近の自動計算を使う
        if let rate = product?.priceTaxRate ?? priorRate { initial.rate = rate }
        _input = State(initialValue: record?.input ?? initial)
    }

    // 編集前から参照している項目は、アーカイブ後も履歴から開ける
    private var product: Product? {
        products.first { $0.id == productID && (!$0.archived || $0.id == record?.productID) }
    }
    private var store: Store? {
        stores.first { $0.id == storeID && (!$0.archived || $0.id == record?.storeID) }
    }
    private func comparison(for basis: PriceBasis = .item) -> PriceStats {
        let comparable = records.filter { $0.productID == productID && $0.id != record?.id }
        if isEstimate {
            return PriceStats.through(RecordDay.key(preparingRecord ? date : .now), in: comparable, basis: basis)
        }
        return PriceStats.before(RecordDay.key(date), in: comparable, basis: basis)
    }
    /// 比較中の商品で最も新しい記録（店舗は問わない）
    private var latestRecord: PriceRecord? {
        records.filter { $0.productID == productID && $0.id != record?.id && $0.price(for: comparisonBasis) != nil }
            .max { ($0.day, $0.createdAt) < ($1.day, $1.createdAt) }
    }
    private var isEstimate: Bool { record == nil }
    private var preview: Result<PriceResult, Error> {
        Result {
            let result = try PriceCalculator.calculate(input, version: calculationVersion)
            // 数量や詳細欄を変更した場合も、保存前に支払額の上限を確認する
            guard result.total <= PriceEntryLimits.maximumPayment else {
                throw PriceError.message(PriceEntryLimits.paymentLimitMessage)
            }
            return result
        }
    }
    private var hasPrice: Bool { !clean(input.mode == .automatic ? input.price : input.directPrice).isEmpty }
    private var canSave: Bool { product != nil && store != nil && (try? preview.get()) != nil }

    @ViewBuilder
    var body: some View {
        if isEstimate {
            form
        } else {
            form
                .navigationTitle("価格を編集")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden()
                .toolbar(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("キャンセル") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) { Button("保存", action: save).disabled(!canSave) }
                }
        }
    }

    private var form: some View {
        ScrollViewReader { scroll in
            Form {
                if isEstimate {
                    estimateSection
                    if hasPrice { resultSection.id("price-result") }
                    if preparingRecord {
                        Section("記録情報") { datePicker.id("record-details") }
                        storePicker(scroll)
                        Section {
                            Button("保存", action: save).disabled(!canSave)
                            Button("比較に戻る") {
                                error = nil
                                preparingRecord = false
                            }
                        }
                    }
                } else {
                    Section { datePicker }
                    CatalogPicker(title: "商品", choices: products.map(\.choice), selected: product?.id,
                                  onSearchFocus: { scroll.scrollTo("商品", anchor: .top) }, onSelect: { productID = $0 },
                                  onCreate: { name in
                                      let item = Product(name: name)
                                      return context.saveNew(item) ? item.id : nil
                                  }) { request in
                        ProductEditor(product: products.first { $0.id == request.choice?.id }, name: request.name) {
                            request.onSave($0.id)
                        }
                    }
                    storePicker(scroll)
                    Section("価格") { editFields }
                    if input.mode == .automatic {
                        Section("割引・値引き・ポイント") {
                            adjustmentFields
                        }
                    }
                    if hasPrice { resultSection.id("price-result") }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                additionalContent()
            }
            .onChange(of: celebration) {
                // 結果欄が画面外にあっても底値更新を確認できるようにする
                withAnimation { scroll.scrollTo("price-result", anchor: .center) }
            }
            .onChange(of: preparingRecord) {
                if preparingRecord {
                    withAnimation(reduceMotion ? nil : .easeInOut) { scroll.scrollTo("record-details", anchor: .top) }
                }
            }
            .onChange(of: hasPrice) { if hasPrice { didSave = false } }
            .scrollDismissesKeyboard(.interactively)
        }
        .sensoryFeedback(.success, trigger: celebration)
    }

    private var datePicker: some View {
        DatePicker("日付", selection: $date, displayedComponents: .date)
            .environment(\.calendar, RecordDay.calendar)
    }

    private func storePicker(_ scroll: ScrollViewProxy) -> some View {
        CatalogPicker(title: "店舗", choices: stores.map(\.choice), selected: store?.id,
                      onSearchFocus: { scroll.scrollTo("店舗", anchor: .top) }, onSelect: selectStore,
                      onCreate: { name in
                          let item = Store(name: name)
                          return context.saveNew(item) ? item.id : nil
                      }) { request in
            StoreEditor(store: stores.first { $0.id == request.choice?.id }, name: request.name) { request.onSave($0.id) }
        }
    }

    private var estimateSection: some View {
        Section("価格を比較") {
            priceInputField
            if !hasPrice, let latest = latestRecord {
                PricePair(bottom: comparison(for: comparisonBasis).minimum, latest: latest.price(for: comparisonBasis),
                          latestNote: "\(RecordDay.label(latest.day)) · \(stores.first { $0.id == latest.storeID }?.name ?? "店舗不明")")
            }
            DisclosureGroup("数量・値引き・ポイントなど", isExpanded: $showingOptions) {
                commonPriceOptions
                if input.mode == .automatic {
                    automaticOptions
                    adjustmentFields
                } else {
                    directOptions
                }
            }
            if didSave { Label("価格を記録しました", systemImage: "checkmark.circle") }
        }
    }

    private var commonPriceOptions: some View {
        Group {
            Dropdown(title: "入力方式", selection: $input.mode, options: EntryMode.allCases) { $0.rawValue }
            NumberField(title: "数量", value: $input.quantity, unit: "点", maximum: 9_999, onConfirm: celebrateIfNeeded)
        }
    }

    private var editFields: some View {
        Group {
            commonPriceOptions
            priceInputField
            if input.mode == .automatic {
                automaticOptions
            } else {
                directOptions
            }
        }
    }

    private var automaticOptions: some View {
        Dropdown(title: "売値の単位", selection: $input.bundled, options: [false, true]) { $0 ? "まとめ売りの合計" : "1点あたり" }
    }

    private var priceInputField: some View {
        Group {
            // ポイント払い後の残額には、専用の入力欄を使う
            if input.mode == .direct && input.directAfterPoints {
                NumberField(title: "値引き後の商品別税込額", value: $input.directPrice,
                            maximum: PriceEntryLimits.maximumInput, onConfirm: celebrateIfNeeded)
            } else {
                PriceKeypadField(input: $input, calculationVersion: $calculationVersion,
                                 showsPaymentTotal: isEstimate) {
                    rememberProductPriceSettings()
                    celebrateIfNeeded()
                }
            }
        }
    }

    private var directOptions: some View {
        Group {
            Dropdown(title: "税込額の区分", selection: $input.directAfterPoints, options: [false, true]) {
                $0 ? "ポイント払い後" : "ポイント払い前"
            }
            NumberField(title: "ポイント払い", value: $input.directRedeemed,
                        maximum: PriceEntryLimits.maximumInput, onConfirm: celebrateIfNeeded)
            NumberField(title: "獲得ポイント（円相当）", value: $input.directEarned,
                        maximum: PriceEntryLimits.maximumInput, onConfirm: celebrateIfNeeded)
            if input.directAfterPoints {
                Text("この商品に使ったポイント払いの金額も入力してください")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var adjustmentFields: some View {
        Group {
            ForEach($input.adjustments) { $row in
                if row.kind == .fraction {
                    NumberField(title: "\(row.title)の分子", value: $row.input, unit: "",
                                maximum: PriceEntryLimits.maximumInput, onConfirm: celebrateIfNeeded)
                    NumberField(title: "\(row.title)の分母", value: $row.denominator, unit: "",
                                maximum: PriceEntryLimits.maximumInput, onConfirm: celebrateIfNeeded)
                } else {
                    // 詳細入力でも今日の価格シートと同じ値引率の範囲を使う
                    NumberField(title: row.title, value: $row.input,
                                unit: row.kind.isRate ? "%" : (row.usesPoints && row.kind.supportsPoints ? "P" : "円"),
                                decimal: row.kind == .percentage,
                                minimum: row.kind == .percentage ? PriceEntryLimits.minimumDiscount : 0,
                                maximum: row.kind == .percentage ? PriceEntryLimits.maximumDiscount : PriceEntryLimits.maximumInput,
                                onConfirm: celebrateIfNeeded)
                }
            }
            Menu {
                ForEach(AdjustmentKind.allCases, id: \.self) { kind in
                    Button(kind.label) {
                        // 新しい計算方式では追加した調整も税を足す前に置く
                        let basis: TaxBasis = calculationVersion < 3 ? input.tax : .excluding
                        input.adjustments.append(Adjustment(kind, tax: basis))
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
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        switch preview {
        case .success(let value):
            Section(isEstimate ? "仮入力の結果" : "計算結果") {
                // 内容量別の比較では、同じ比較単位の記録だけを集計する
                if let basis = value.contentBasis, let price = value.price(for: basis) {
                    PriceComparison(price: price, target: nil, stats: comparison(for: basis), basis: basis,
                                    sparkles: showSparkles, isEstimate: isEstimate)
                }
                PriceComparison(price: value.taxInclusiveUnitPrice, target: newProduct?.target ?? product?.target,
                                stats: comparison(), sparkles: showSparkles && value.contentBasis == nil, isEstimate: isEstimate)
                if 1 < value.quantity { LabeledContent("税込支払額の合計（\(value.quantity)点）", value: yen(value.total)) }
                if 0 < value.earned { LabeledContent("実質価格（ポイント還元後・参考）", value: yen(value.effectiveTotal)) }
                if 0 < value.redeemed { LabeledContent("現金・カードなどで支払う額", value: yen(value.paid)) }
                if value.total < Decimal(value.earned) {
                    Label("獲得ポイントが税込支払額を超えています", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
                DisclosureGroup("明細") {
                    ForEach(value.lines) { line in
                        LabeledContent {
                            // 明細の先頭は入力価格、以降は計算の内訳を表示する
                            Text(line.id == value.lines.first?.id ? yen(line.amount) : yenWithCents(line.amount))
                                .monospacedDigit()
                        } label: {
                            Text(line.title)
                            if let basis = line.basis { Text("対象額 \(yen(basis))").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if 0 < value.redeemed { LabeledContent("ポイント払い", value: yen(value.redeemed)) }
                    if 0 < value.earned { LabeledContent("獲得ポイント", value: yen(value.earned)) }
                }
                if isEstimate {
                    if !preparingRecord && product != nil {
                        Button("記録する", systemImage: "plus.circle") { preparingRecord = true }
                    }
                    Button("仮入力を消去", action: clearEstimate)
                        .foregroundStyle(.secondary)
                }
            }
        case .failure(let error):
            Section(isEstimate ? "仮入力の結果" : "計算結果") {
                Text(error.localizedDescription).foregroundStyle(.red)
                if isEstimate { Button("仮入力を消去", action: clearEstimate).foregroundStyle(.secondary) }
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
        // 記録用の店舗を選び直しても、すでに比較した価格の条件は保持する
        if isEstimate && !hasPrice && input.adjustments.allSatisfy({ clean($0.input).isEmpty }) {
            if let template = item.pricing {
                input.adjustments = template.currentAdjustments
            } else if hadTemplate {
                input.adjustments = PriceInput.standardAdjustments()
            }
        }
    }

    private func rememberProductPriceSettings() {
        // 新規入力で確定した設定だけを、次回用に商品へ保存する
        guard let newProduct else { return }
        let previousRate = newProduct.priceTaxRate
        let previousContentData = newProduct.priceContentData
        let rate = input.mode == .automatic ? input.rate : previousRate
        let contentChanged = newProduct.savedPriceContent != input.content
        guard previousRate != rate || contentChanged else { return }
        do {
            if contentChanged {
                newProduct.priceContentData = try input.content.map { try JSONEncoder().encode($0) }
            }
            newProduct.priceTaxRate = rate
            try context.save()
        } catch {
            // 保存に失敗した場合は商品に保持していた設定を戻す
            newProduct.priceTaxRate = previousRate
            newProduct.priceContentData = previousContentData
            self.error = "商品の入力設定を保存できませんでした"
        }
    }

    private func celebrateIfNeeded() {
        guard !celebrated, let result = try? preview.get() else { return }
        let basis = result.contentBasis ?? .item
        guard let price = result.price(for: basis), let bottom = comparison(for: basis).minimum,
              price < bottom else { return }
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
        guard !isEstimate || preparingRecord else { return }
        guard let product, let store else { return }
        do {
            let result = try preview.get()
            let day = RecordDay.key(date)
            let savedRecord: PriceRecord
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
                record.total = NSDecimalNumber(decimal: result.total).intValue
                record.effectiveTotal = NSDecimalNumber(decimal: result.effectiveTotal).intValue
                record.isDirect = input.mode == .direct
                record.calculationVersion = calculationVersion
                savedRecord = record
            } else {
                savedRecord = try PriceRecord(productID: product.id, storeID: store.id, day: day,
                                              listPrice: product.listPrice, input: input, result: result)
                context.insert(savedRecord)
            }
            // 自動計算の入力設定は、価格記録と一緒に店舗へ保存する
            if input.mode == .automatic {
                store.pricingData = try JSONEncoder().encode(input.storePricing(version: calculationVersion))
            }
            try context.save()
            if isEstimate {
                // 店舗設定の保存有無にかかわらず、確定した価格記録を一覧へ通知する
                onRecordSaved(savedRecord)
                clearEstimate()
                didSave = true
            } else {
                dismiss()
            }
        } catch {
            context.rollback()
            self.error = "価格を保存できませんでした。\(error.localizedDescription)"
        }
    }

    private func clearEstimate() {
        // 税区分や入力欄の並びは残し、今回の値だけを消す
        var next = PriceInput()
        next.mode = input.mode
        next.tax = input.tax
        next.rate = input.rate
        next.content = newProduct?.priceContent
        next.adjustments = input.storePricing().adjustments
        input = next
        date = .now
        preparingRecord = false
        error = nil
        celebrated = false
        showSparkles = false
        didSave = false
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
                if row.usesPoints { NumberField(title: "1ポイントの円相当額", value: $row.pointValue, decimal: true, maximum: 1_000) }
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
