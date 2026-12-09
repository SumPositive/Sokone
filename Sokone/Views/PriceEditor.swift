//
//  店頭価格の比較と記録編集
//  仮入力と保存済み記録の編集で同じ価格計算を使う
//

import SwiftData
import SwiftUI

struct PriceEditor<AdditionalContent: View>: View {
    private struct Draft: Equatable {
        let storeID: UUID?
        let day: Int
        let wasPurchased: Bool
        let input: PriceInput
        let calculationVersion: Int
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Product.name) private var products: [Product]
    @Query(sort: \Store.name) private var stores: [Store]
    @Query private var records: [PriceRecord]
    private let newProduct: Product?
    private let record: PriceRecord?
    private let recordsPurchase: Bool
    private let comparisonBasis: PriceBasis
    private let onRecordSaved: (PriceRecord) -> Void
    private let additionalContent: () -> AdditionalContent
    // 記録を編集しても、紐づく商品は変更しない
    private let productID: UUID?
    @State private var storeID: UUID?
    @State private var date: Date
    @State private var input: PriceInput
    @State private var error: String?
    @State private var confirmingRecordDeletion = false
    @State private var celebrated = false
    @State private var celebration = 0
    @State private var showSparkles = false
    @State private var preparingRecord = false
    @State private var didSave = false
    @State private var wasPurchased: Bool
    @State private var calculationVersion: Int
    @State private var initialDraft: Draft

    init(product: Product? = nil, priorStore: Store? = nil, priorRate: Int? = nil, record: PriceRecord? = nil,
         comparisonBasis: PriceBasis = .item, recordsPurchase: Bool = false,
         onRecordSaved: @escaping (PriceRecord) -> Void = { _ in },
         @ViewBuilder additionalContent: @escaping () -> AdditionalContent) {
        newProduct = record == nil ? product : nil
        self.record = record
        self.recordsPurchase = recordsPurchase
        self.comparisonBasis = comparisonBasis
        self.onRecordSaved = onRecordSaved
        self.additionalContent = additionalContent
        let productID = record?.productID ?? product?.id
        let storeID = record?.storeID ?? priorStore?.id
        let date = record.map { RecordDay.date($0.day) } ?? .now
        // 新しい記録は「記録だけ」から始める
        let wasPurchased = record?.wasPurchased ?? false
        let version = record?.calculationVersion ?? PriceCalculator.currentVersion
        self.productID = productID
        _storeID = State(initialValue: storeID)
        _date = State(initialValue: date)
        _wasPurchased = State(initialValue: wasPurchased)
        _calculationVersion = State(initialValue: version)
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
        let initialInput = record?.input ?? initial
        _input = State(initialValue: initialInput)
        _initialDraft = State(initialValue: Draft(storeID: storeID, day: RecordDay.key(date),
                                                 wasPurchased: wasPurchased, input: initialInput, calculationVersion: version))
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
        if record == nil {
            let comparisonDate = isEstimate && !preparingRecord ? Date.now : date
            return PriceStats.through(RecordDay.key(comparisonDate), in: comparable, basis: basis)
        }
        return PriceStats.before(RecordDay.key(date), in: comparable, basis: basis)
    }
    /// 比較中の商品で最も新しい記録（店舗は問わない）
    private var latestRecord: PriceRecord? {
        records.filter { $0.productID == productID && $0.id != record?.id && $0.price(for: comparisonBasis) != nil }
            .max { ($0.day, $0.createdAt) < ($1.day, $1.createdAt) }
    }
    private var isEstimate: Bool { record == nil && !recordsPurchase }

    private var recordRowInsets: EdgeInsets? {
        // 新しい記録と記録の編集では、標準の行高を保ちながら上下の余白を減らす
        isEstimate ? nil : EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16)
    }

    private func buySignalBasis(for result: PriceResult) -> PriceBasis {
        // 選んだ比較単位で判定し、換算できない入力は1点あたりで比較する
        result.contentBasis == comparisonBasis ? comparisonBasis : .item
    }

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

    private var hasChanges: Bool {
        // 画面を開いた時点の入力と比較し、変更を元に戻したら標準の戻る矢印に戻す
        Draft(storeID: storeID, day: RecordDay.key(date), wasPurchased: wasPurchased,
              input: input, calculationVersion: calculationVersion) != initialDraft
    }

    @ViewBuilder
    var body: some View {
        if isEstimate {
            form
        } else {
            form
                .modifier(EditorNavigation(title: record == nil ? "新しい記録" : "記録を編集",
                                           hasChanges: hasChanges, canSave: canSave,
                                           onCancel: { dismiss() }, onSave: save))
        }
    }

    private var form: some View {
        ScrollViewReader { scroll in
            Form {
                if isEstimate {
                    estimateSection
                    if hasPrice { resultSection.id("price-result") }
                    if preparingRecord {
                        Section {
                            datePicker.id("record-details")
                            Toggle("買いました", isOn: $wasPurchased)
                        } header: {
                            panelHeading("記録情報")
                        }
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
                    // 新規と編集で同じパネルを使い、商品名は日付の上に固定表示する
                    Section {
                        if let item = newProduct ?? product {
                            VStack(alignment: .leading, spacing: 4) {
                                // 見出しは付けず、商品名を左寄せで表示する
                                Text(item.name).oneLineName()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityLabel(Text("商品 \(item.name)"))
                                // 2行目以降にメモを行数の制限なく全文表示する
                                if let memo = item.memo, !memo.isEmpty {
                                    Text(memo).font(.footnote).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .listRowInsets(recordRowInsets)
                        }
                        datePicker
                            .listRowInsets(recordRowInsets)
                        VStack(spacing: 2) {
                            priceInputField
                            // 内容量が有効なら、2行目に換算単位あたりの価格を右寄せで添える
                            if let line = contentPriceLine {
                                decimalText(line).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            // 3行目に、推移グラフと同じ基準で判定を示す
                            if let verdict = priceVerdict {
                                // Label は丸と文字の間が広いため、HStack で間隔を詰める
                                HStack(spacing: 3) {
                                    Image(systemName: "circle.fill").font(.caption2).foregroundStyle(verdict.color)
                                        .accessibilityHidden(true)
                                    Text(verdict.title)
                                }
                                .font(.footnote.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .center)
                            }
                        }
                        .listRowInsets(recordRowInsets)
                        // 買ったときだけオンにする。新しい記録では初期値をオフにする
                        Toggle("買いました", isOn: $wasPurchased)
                            .listRowInsets(recordRowInsets)
                    }
                    storePicker(scroll)
                    if hasPrice, case .failure(let calculationError) = preview {
                        Section { Text(calculationError.localizedDescription).foregroundStyle(.red) }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                additionalContent()
                if record != nil {
                    // 保存済みの記録だけ、フォームの末尾から削除できる
                    Section {
                        Button("この記録を削除する", role: .destructive) {
                            confirmingRecordDeletion = true
                        }
                        .listRowInsets(recordRowInsets)
                    }
                }
            }
            // 新しい記録と記録の編集では、ナビゲーションバーの下に追加の上余白を設けない
            .contentMargins(.top, isEstimate ? nil : 0, for: .scrollContent)
            .listSectionSpacing(isEstimate ? .default : .custom(8))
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
        .confirmationDialog("この価格記録を削除しますか？", isPresented: $confirmingRecordDeletion,
                            titleVisibility: .visible) {
            Button("削除", role: .destructive, action: deleteRecord)
            Button("キャンセル", role: .cancel) {}
        }
    }

    private var datePicker: some View {
        // 日付選択のボタンには曜日が出ないため、横に曜日を添える
        HStack {
            Text("日付")
            Spacer(minLength: 8)
            DatePicker("日付", selection: $date, displayedComponents: .date)
                .labelsHidden()
                .environment(\.calendar, RecordDay.calendar)
            Text(RecordDay.weekdayLabel(date)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }

    private func storePicker(_ scroll: ScrollViewProxy) -> some View {
        CatalogPicker(title: "店舗", choices: stores.map(\.choice), selected: store?.id, compact: !isEstimate,
                      onSearchFocus: { scroll.scrollTo("店舗", anchor: .top) }, onSelect: selectStore,
                      onCreate: { name in
                          let item = Store(name: name)
                          return context.saveNew(item) ? item.id : nil
                      }) { request in
            StoreEditor(store: stores.first { $0.id == request.choice?.id }, name: request.name) { request.onSave($0.id) }
        }
    }

    private var estimateSection: some View {
        Section {
            priceInputField
            if !hasPrice, let latest = latestRecord {
                PricePair(bottom: comparison(for: comparisonBasis).minimum, latest: latest.price(for: comparisonBasis),
                          latestNote: "\(RecordDay.label(latest.day)) · \(stores.first { $0.id == latest.storeID }?.name ?? "店舗不明")")
            }
            if didSave { Label("価格を記録しました", systemImage: "checkmark.circle") }
        } header: {
            panelHeading("価格を比較")
        }
    }

    private var priceVerdict: (title: LocalizedStringKey, color: Color)? {
        guard let value = try? preview.get() else { return nil }
        // 選んだ日付までの履歴を使い、編集時はその記録自体を比較から外す
        let day = RecordDay.key(date)
        let history = records.filter { $0.productID == productID && $0.id != record?.id && $0.day <= day }
        let preferredBasis = PriceTrendReference.preferredBasis(in: history)
        let basis = value.contentBasis == preferredBasis ? preferredBasis : .item
        guard let price = value.price(for: basis),
              let verdict = PriceTrendReference(history, basis: basis).verdict(for: price) else { return nil }
        switch verdict {
        case .bottom: return ("底値だ", .blue)
        case .buyTime: return ("買いどき", .green)
        case .expensive: return ("高いよ", .orange)
        }
    }

    /// 内容量が入力されていれば、100gあたりなどに換算した価格を表示する
    private var contentPriceLine: String? {
        guard let value = try? preview.get(), let basis = value.contentBasis,
              let price = value.price(for: basis) else { return nil }
        return "\(basis.label) \(yen(price))"
    }

    private var priceInputField: some View {
        // 記録の入力・編集とも、計算後の税込支払額から同じテンキーを開く
        let sheetTitle: LocalizedStringKey = record == nil ? "今日の価格" : "この日の価格"
        return PriceKeypadField(input: $input, calculationVersion: $calculationVersion,
                                showsPaymentTotal: true,
                                paymentTitle: isEstimate ? "今日の価格（支払額）" : sheetTitle,
                                sheetTitle: sheetTitle) {
            rememberProductPriceSettings()
            if isEstimate { celebrateIfNeeded() }
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        switch preview {
        case .success(let value):
            let signalBasis = buySignalBasis(for: value)
            Section(isEstimate ? "仮入力の結果" : "計算結果") {
                // 内容量別の比較では、同じ比較単位の記録だけを集計する
                if let basis = value.contentBasis, let price = value.price(for: basis) {
                    PriceComparison(price: price, stats: comparison(for: basis), basis: basis,
                                    showsBuySignal: signalBasis == basis,
                                    sparkles: showSparkles && signalBasis == basis, isEstimate: isEstimate)
                }
                PriceComparison(price: value.taxInclusiveUnitPrice, stats: comparison(),
                                showsBuySignal: signalBasis == .item,
                                sparkles: showSparkles && signalBasis == .item, isEstimate: isEstimate)
                if 1 < value.quantity { LabeledContent("税込支払額の合計（\(value.quantity)点）") { yenText(value.total) } }
                if 0 < value.earned { LabeledContent("実質価格（ポイント還元後・参考）") { yenText(value.effectiveTotal) } }
                if 0 < value.redeemed { LabeledContent("現金・カードなどで支払う額") { yenText(value.paid) } }
                if value.total < Decimal(value.earned) {
                    Label("獲得ポイントが税込支払額を超えています", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
                DisclosureGroup("明細") {
                    ForEach(value.lines) { line in
                        LabeledContent {
                            // 明細の先頭は入力価格、以降は計算の内訳を表示する
                            decimalText(line.id == value.lines.first?.id ? yen(line.amount) : yenWithCents(line.amount))
                                .monospacedDigit()
                        } label: {
                            Text(line.title)
                            if let basis = line.basis { Text("対象額 \(yen(basis))").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    if 0 < value.redeemed { LabeledContent("ポイント払い") { yenText(value.redeemed) } }
                    if 0 < value.earned { LabeledContent("獲得ポイント") { yenText(value.earned) } }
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

    private func selectStore(_ id: UUID) {
        // 追加直後に一覧の更新が間に合わない場合も、保存済みの店舗を選べるようにする
        let item = stores.first { $0.id == id }
            ?? (try? context.fetch(FetchDescriptor<Store>(predicate: #Predicate { $0.id == id })))?.first
        guard let item else { return }
        rememberStoreSelection(item)
        guard item.id != storeID else { return }
        let hadTemplate = store?.pricing != nil
        storeID = item.id
        // 記録用の店舗を選び直しても、すでに比較した価格の条件は保持する
        if record == nil && !hasPrice && input.adjustments.allSatisfy({ clean($0.input).isEmpty }) {
            if let template = item.pricing {
                input.adjustments = template.currentAdjustments
            } else if hadTemplate {
                input.adjustments = PriceInput.standardAdjustments()
            }
        }
    }

    private func rememberStoreSelection(_ store: Store) {
        // 新規記録で選んだ店舗は、価格を保存しない場合も次回に引き継ぐ
        guard let newProduct, !store.archived else { return }
        let previousStoreID = newProduct.lastSelectedStoreID
        guard previousStoreID != store.id else { return }
        newProduct.lastSelectedStoreID = store.id
        do {
            try context.save()
        } catch {
            newProduct.lastSelectedStoreID = previousStoreID
            self.error = "最後に選んだ店舗を保存できませんでした"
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
        let basis = buySignalBasis(for: result)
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
            // 確認しただけの価格は購入回数に含めない
            savedRecord.wasPurchased = wasPurchased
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

    private func deleteRecord() {
        guard let record else { return }
        do {
            // 削除が保存されたら記録一覧へ戻る
            try context.deletePriceRecord(record)
            dismiss()
        } catch {
            self.error = "価格記録を削除できませんでした"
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
        wasPurchased = false
        preparingRecord = false
        error = nil
        celebrated = false
        showSparkles = false
        didSave = false
    }
}
