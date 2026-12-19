//
//  店頭価格の比較と記録編集
//  仮入力と保存済み記録の編集で同じ価格計算を使う
//

import SwiftData
import SwiftUI
import UIKit

struct PriceEditor<AdditionalContent: View>: View {
    private struct Draft: Equatable {
        let storeID: UUID
        let day: Int
        let wasPurchased: Bool
        let memo: String?
        let input: PriceInput
        let calculationVersion: Int
    }

    private struct RecordComparison {
        let draft: PriceHistoryChart.Comparison
        let history: PriceHistorySnapshot
        let reference: PriceTrendReference
    }

    private struct StorePickerRequest: Identifiable {
        let id = UUID()
        let choices: [CatalogChoice]
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(RecordPlanStore.self) private var recordPlans
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.recordToday) private var recordToday
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    // 対象の商品だけを読み、ほかの商品の変更で画面を作り直さない
    @Query private var products: [Product]
    @Query(sort: \Store.name) private var stores: [Store]
    @Query private var records: [PriceRecord]
    private let newProduct: Product?
    private let record: PriceRecord?
    private let recordsPurchase: Bool
    private let onRecordSaved: (PriceRecord) -> Void
    private let additionalContent: () -> AdditionalContent
    // 記録を編集しても、紐づく商品は変更しない
    private let productID: UUID?
    private let recordID: UUID?
    @State private var storeID: UUID
    @State private var date: Date
    @State private var showingCalendar = false
    @State private var storePickerRequest: StorePickerRequest?
    @State private var selectedChartDays: [Int] = []
    @State private var input: PriceInput
    @State private var error: String?
    @State private var confirmingRecordDeletion = false
    @State private var celebrated = false
    @State private var celebration = 0
    @State private var showSparkles = false
    @State private var preparingRecord = false
    @State private var didSave = false
    @State private var wasPurchased: Bool
    @State private var memo: String
    @State private var photos: [RecordPhotoReference]
    @State private var isSavingPhoto = false
    @State private var calculationVersion: Int
    @State private var initialDraft: Draft
    @State private var checkedStoreLocation = false
    @State private var selectedStoreManually = false
    @State private var suggestedStoreID: UUID?
    @State private var openedPriceInput = false
    @State private var preserveSuggestedStorePricing = false
    @State private var historyCache = PriceHistoryCache()
    @State private var calculationCache = LastComputedValue<PriceCalculationRequest, Result<PriceResult, Error>>()

    init(product: Product? = nil, priorStore: Store? = nil, priorRate: Int? = nil, priorCapacity: String? = nil,
         record: PriceRecord? = nil,
         recordsPurchase: Bool = false,
         onRecordSaved: @escaping (PriceRecord) -> Void = { _ in },
         @ViewBuilder additionalContent: @escaping () -> AdditionalContent) {
        newProduct = record == nil ? product : nil
        self.record = record
        self.recordsPurchase = recordsPurchase
        self.onRecordSaved = onRecordSaved
        self.additionalContent = additionalContent
        let productID = record?.productID ?? product?.id
        let storeID = record?.storeID ?? priorStore?.id ?? Store.unknownID
        let date = record.map { RecordDay.date($0.day) } ?? .now
        // 新しい記録は「記録だけ」から始める
        let wasPurchased = record?.wasPurchased ?? false
        let version = record?.calculationVersion ?? PriceCalculator.currentVersion
        self.productID = productID
        self.recordID = record?.id
        // 価格比較では対象商品の記録だけを読み、店舗の集計はシートを開くときに行う
        if let productID {
            _records = Query(filter: #Predicate<PriceRecord> { $0.productID == productID })
            _products = Query(filter: #Predicate<Product> { $0.id == productID })
        } else {
            _records = Query(filter: #Predicate<PriceRecord> { _ in false })
            _products = Query(filter: #Predicate<Product> { _ in false })
        }
        _storeID = State(initialValue: storeID)
        _date = State(initialValue: date)
        _wasPurchased = State(initialValue: wasPurchased)
        _memo = State(initialValue: record?.memo ?? "")
        _photos = State(initialValue: record?.photoReferences ?? [])
        _calculationVersion = State(initialValue: version)
        var initial = PriceInput()
        if let template = priorStore?.pricing {
            initial.adjustments = template.currentAdjustments
        }
        // 保存済みの税率がない商品では、その商品の直近の自動計算を使う
        if let rate = product?.priceTaxRate ?? priorRate { initial.rate = rate }
        // 新規入力の容量は前回購入から引き継ぎ、編集時は記録自体の値を使う
        initial.comparisonCapacity = priorCapacity
        let initialInput = record?.input ?? initial
        _input = State(initialValue: initialInput)
        _initialDraft = State(initialValue: Draft(storeID: storeID, day: RecordDay.key(date),
                                                 wasPurchased: wasPurchased, memo: PriceRecord.normalizedMemo(record?.memo),
                                                 input: initialInput, calculationVersion: version))
    }

    // 編集前から参照している項目は、アーカイブ後も履歴から開ける
    private var product: Product? {
        products.first { $0.id == productID && (!$0.archived || recordID != nil) }
    }
    private var store: Store? {
        let originalStoreID = recordID == nil ? nil : initialDraft.storeID
        guard let item = findStore(storeID), !item.archived || item.id == originalStoreID else { return nil }
        return item
    }

    private func findStore(_ id: UUID) -> Store? {
        // 追加直後は一覧への反映を待たず、保存済みの店舗を取得する
        guard id != Store.unknownID else { return nil }
        return stores.first { $0.id == id }
            ?? (try? context.fetchCatalogStore(id: id))
    }
    private var productHistory: PriceHistorySnapshot {
        historyCache.snapshot(for: records.filter { $0.id != recordID })
    }

    private func comparison() -> PriceStats {
        // 仮入力は、画面を開いたまま日付が変わっても今日と比べる
        let comparisonDay = isEstimate && !preparingRecord ? recordToday : RecordDay.key(date)
        return historyCache.stats(for: productHistory, endingOn: comparisonDay, includingDay: record == nil)
    }
    private var isEstimate: Bool { record == nil && !recordsPurchase }

    private var colors: SokonePalette { SokonePalette(colorScheme: colorScheme) }

    private var recordRowInsets: EdgeInsets? {
        // 新しい記録と記録の編集では、標準の行高を保ちながら上下の余白を減らす
        isEstimate ? nil : EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16)
    }

    private var calculation: Result<PriceResult, Error> {
        let request = PriceCalculationRequest(input: input, version: calculationVersion)
        return calculationCache.value(for: request) { request.evaluate() }
    }

    private var preview: Result<PriceResult, Error> {
        // 価格欄と比較・保存で計算結果を共有し、保存用の上限チェックだけを加える
        calculation.flatMap { result in
            result.total <= PriceEntryLimits.maximumPayment
                ? .success(result) : .failure(PriceError.message(PriceEntryLimits.paymentLimitMessage))
        }
    }
    private var hasPrice: Bool { !clean(input.mode == .automatic ? input.price : input.directPrice).isEmpty }
    private var editedRecordExists: Bool {
        guard let recordID else { return true }
        return records.contains { $0.id == recordID }
    }
    // 店舗が分からない場合も「未選択」として保存できる
    private var canSave: Bool { !isSavingPhoto && editedRecordExists && product != nil && (try? preview.get()) != nil }

    private var hasChanges: Bool {
        // 画面を開いた時点の入力と比較し、変更を元に戻したら標準の戻る矢印に戻す
        photos != (record?.photoReferences ?? []) || Draft(storeID: storeID, day: RecordDay.key(date), wasPurchased: wasPurchased,
              memo: PriceRecord.normalizedMemo(memo), input: input, calculationVersion: calculationVersion) != initialDraft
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
                // 新しい記録を開いたときだけ、iOSの許可に従って店舗を推定する
                .task { await suggestStoreByLocation() }
        }
    }

    private var form: some View {
        let comparison = isEstimate ? nil : recordComparison
        return ScrollViewReader { scroll in
            Form {
                if isEstimate {
                    estimateSection
                    if hasPrice { resultSection.id("price-result") }
                    if preparingRecord {
                        Section {
                            datePicker.id("record-details")
                            storePickerRow
                            Toggle("買いました", isOn: $wasPurchased)
                            memoField
                        } header: {
                            panelHeading("記録情報")
                        }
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
                            // 商品セルは価格の推移と同じ標準の行余白を使う
                            ProductSummary(name: item.name, memo: item.memo, announcesProduct: true)
                        }
                        datePicker
                            .listRowInsets(recordRowInsets)
                        storePickerRow
                            .listRowInsets(recordRowInsets)
                        // 日付や店舗を選んだ後も価格の入力先を見つけやすくする
                        priceInputField
                            .padding(.vertical, 3)
                            .listRowBackground(colors.skyBackground)
                            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                            .listRowInsets(recordRowInsets)
                        memoField
                            .listRowInsets(recordRowInsets)
                        photoField
                            .listRowInsets(recordRowInsets)
                    }
                    if let comparison {
                        // 価格が入ったら、判定と購入状態、グラフの詳細を見出しなしの別パネルにまとめる
                        Section {
                            VStack(spacing: 6) {
                                purchaseStatusRow(comparison: comparison)
                                if !comparison.reference.chartRecords.isEmpty {
                                    RecentPriceChart(history: comparison.history, reference: comparison.reference,
                                                     comparison: comparison.draft) { selectedChartDays = $0 }
                                }
                            }
                            .listRowInsets(recordRowInsets)
                            .listRowSeparator(.hidden)
                            if !comparison.reference.chartRecords.isEmpty {
                                // フォームで変更した店名やメモを、保存前でもグラフの詳細に反映する
                                ChartDayDetails(days: selectedChartDays, history: comparison.history, stores: stores,
                                                comparison: comparison.draft,
                                                comparisonStoreName: record.map { _ in store?.name ?? Store.unknownName },
                                                comparisonMemo: record == nil ? nil : memo,
                                                comparisonCapacityDetail: (try? calculation.get()).flatMap {
                                                    input.capacityBreakdown(paymentTotal: $0.total)
                                                },
                                                comparisonPhotos: photos, onRemoveComparisonPhoto: { reference in
                                                    // 比較中の添付は、記録を保存するまで下書きだけを変更する
                                                    photos.removeAll { $0.id == reference.id }
                                                }) { _, label in
                                    label
                                }
                                .listRowInsets(recordRowInsets)
                            }
                        }
                    }
                    if hasPrice, case .failure(let calculationError) = preview {
                        Section { Text(calculationError.localizedDescription).foregroundStyle(.red) }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                additionalContent()
                if record != nil {
                    // 保存済みの記録だけ、フォームの末尾から削除できる
                    Section {
                        Button(role: .destructive) {
                            confirmingRecordDeletion = true
                        } label: {
                            Label("この記録を削除する", systemImage: "trash")
                                .labelStyle(.titleAndIcon)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(recordRowInsets)
                    } header: {
                        // 削除パネルの上だけ余白を広げる
                        Color.clear.frame(height: 16).accessibilityHidden(true)
                    }
                }
            }
            .sokoneListBackground()
            // メモ入力後は下にドラッグしてキーボードを閉じられる
            .scrollDismissesKeyboard(.interactively)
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
            .onChange(of: recordToday) { previousDay, _ in
                // 新しい記録で日付を変えていなければ、日付が変わったら今日に合わせる
                guard record == nil, RecordDay.key(date) == previousDay else { return }
                date = .now
                if initialDraft.day == previousDay {
                    initialDraft = Draft(storeID: initialDraft.storeID, day: RecordDay.key(date),
                                         wasPurchased: initialDraft.wasPurchased, memo: initialDraft.memo,
                                         input: initialDraft.input, calculationVersion: initialDraft.calculationVersion)
                }
            }
            .onChange(of: editedRecordExists) { _, exists in
                // 店舗と一緒に編集中の記録が削除されたら、保存せず一覧へ戻る
                if !exists { dismiss() }
            }
            .onChange(of: comparison?.draft.day) { selectedChartDays = [] }
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(item: $storePickerRequest) { request in storePickerSheet(choices: request.choices) }
        .sensoryFeedback(.success, trigger: celebration)
        .confirmationDialog("この記録を削除しますか？", isPresented: $confirmingRecordDeletion,
                            titleVisibility: .visible) {
            Button("削除", role: .destructive, action: deleteRecord)
            Button("キャンセル", role: .cancel) {}
        }
    }

    private var memoField: some View {
        // 記録メモは入力した行数に合わせて広げる
        MemoField(text: $memo, limit: PriceRecord.memoLimit, expandsWithText: true)
    }

    private var photoField: some View {
        // ファイルは保持せず、保存するのは写真ライブラリへの参照だけ
        RecordPhotoRow(references: $photos, isSaving: $isSavingPhoto)
    }

    private var datePicker: some View {
        // 記録一覧と日付の書式を揃え、月日をアクセント色で表示する
        let dateText = RecordDateText(date: date, monthDayFont: .title3, secondaryFont: .footnote,
                                      monthDayColor: colors.skyText)
        return Button {
            showingCalendar = true
        } label: {
            // 大きな文字では日付を次の行に送る
            AZAdaptiveControlRow {
                Text("日付").font(.body.weight(.medium))
            } control: {
                dateText
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("日付")
        .accessibilityValue(dateText.plainText)
        .sheet(isPresented: $showingCalendar) {
            calendarSheet
        }
    }

    private var calendarSheet: some View {
        NavigationStack {
            ScrollView {
                RecordDateCalendar(date: date, locale: RecordDay.gregorianLocale(locale)) { selected in
                    // 日をタップすると確定し、シートを閉じる
                    date = selected
                    showingCalendar = false
                }
                // 7列の幅を優先して左右の余白を抑える
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                .background(colors.controlSurface, in: RoundedRectangle(cornerRadius: 18))
                .frame(maxWidth: 380)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .sokoneCanvasBackground()
            .navigationTitle("日付")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingCalendar = false } label: {
                        Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
                    }
                }
                // 過去の月を見ていても今日の日付を直接選べる
                ToolbarItem(placement: .topBarTrailing) {
                    Button("今日") {
                        date = .now
                        showingCalendar = false
                    }
                    .accessibilityHint("今日を選んで閉じます")
                }
            }
        }
        // 6週分を確保し、大きな文字のときはスクロールでも選べるようにする
        .presentationDetents([.height(456), .large])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .opaqueSheetBackground()
    }

    private var storePickerRow: some View {
        let storeName = store?.name ?? Store.unknownName
        // 店舗名を右端に揃え、行全体で店舗選択シートを開けるようにする
        return Button {
            // 候補の集計結果をシートの表示要求に含め、初回から一覧に渡す
            storePickerRequest = StorePickerRequest(choices: loadStoreChoices() ?? [])
        } label: {
            // 長い店舗名は日付と同じく2段にし、未選択でも操作できる色にする
            AZAdaptiveControlRow {
                Text("店舗").font(.body.weight(.medium))
            } control: {
                Text(verbatim: storeName)
                    .foregroundStyle(colors.skyText)
                    .font(.body.weight(.medium))
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("店舗")
        .accessibilityValue(storeName)
    }

    private func storePickerSheet(choices: [CatalogChoice]) -> some View {
        let selected = store?.id ?? Store.unknownID
        return CatalogPicker(title: "店舗", choices: choices, reloadChoices: loadStoreChoices, fixedChoice: Store.unknownChoice,
                             selected: selected, selectionNote: suggestedStoreID == selected ? "場所から選択" : nil,
                             helpText: storeHelpText, onSelect: selectStore, checkAddition: {
            try CatalogRegistrationKind.store.requireSlot(in: context, plan: recordPlans.plan)
        }) { request in
            StoreEditor(store: request.choice.flatMap { findStore($0.id) }, name: request.name) { request.onSave($0.id) }
        }
    }

    private func loadStoreChoices() -> [CatalogChoice]? {
        // シートを開くときと保存時にだけ集計し、検索中はこの順序を使う
        return try? context.fetchCatalogStoreChoices()
    }

    // 店舗の探し方と新規記録での初期選択を同じヘルプにまとめる
    private var storeHelpText: LocalizedStringResource {
        """
        **店舗を探す・追加する**
        店舗名や住所で検索し、候補から選びます。新しく登録するには「＋」をタップして店舗名を入力し、保存します。登録済みの店舗は「編集」から変更できます。

        **場所から店舗を選ぶ**
        位置情報を許可すると、新しい記録を開いたときに、近くの店舗が自動で選ばれます。許可はiOSの設定で変更できます。

        **同じ店舗名で複数の支店を使う**
        同じ店舗名を手動で選んで価格を保存すると、支店ごとの位置を最大10か所まで覚えます。上限に達した場合は、利用日数が最も少ない場所から入れ替えます。同数の場合は、最後の利用日が古い場所が入れ替わります。

        **場所から判断できないとき**
        直近90日間に同じ場所で2店舗以上をそれぞれ2日以上選んだ場合は、その商品の前回店舗を表示します。
        位置情報が使えないときや条件を満たす候補がないときは、その商品で前回選んだ店舗を表示します。引き継げる店舗がなければ「未選択」になります。どの候補もタップして変更できます。
        """
    }

    private var estimateSection: some View {
        let history = productHistory
        return Section {
            priceInputField
            if !hasPrice, let latest = history.records.first(where: { history.prices[$0.id] != nil }) {
                PricePair(bottom: comparison().minimum, latest: history.prices[latest.id],
                          latestNote: "\(RecordDay.label(latest.day)) · \(stores.first { $0.id == latest.storeID }?.name ?? Store.unknownName)")
            }
            if didSave { Label("価格を記録しました", systemImage: "checkmark.circle") }
        } header: {
            panelHeading("価格を比較")
        }
    }

    private var recordComparison: RecordComparison? {
        // 選んだ日付までの履歴を使い、編集時はその記録自体を比較から外す
        guard hasPrice, let value = try? preview.get() else { return nil }
        let history = productHistory
        let day = RecordDay.key(date)
        return RecordComparison(draft: .init(day: day, price: value.taxInclusiveUnitPrice, wasPurchased: wasPurchased),
                                history: history,
                                reference: historyCache.reference(for: history, through: day))
    }

    private func purchaseStatusRow(comparison: RecordComparison) -> some View {
        // 判定と購入状態は色だけに頼らず、文字と記号でも区別する
        AZAdaptiveControlRow {
            if let verdict = comparison.reference.verdict(for: comparison.draft.price) {
                let display = priceVerdict(verdict)
                HStack(spacing: 5) {
                    Image(systemName: display.symbol)
                        .foregroundStyle(display.color)
                        .accessibilityHidden(true)
                    Text(display.title)
                        .foregroundStyle(verdict == .buyTime ? colors.buyTimeText : Color.primary)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(display.background, in: Capsule())
            }
        } control: {
            Button {
                wasPurchased.toggle()
            } label: {
                // 未購入は青枠、購入済みは青い塗りと丸チェックで示す
                HStack(spacing: 8) {
                    Text("買った")
                    Image(systemName: wasPurchased ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .accessibilityHidden(true)
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(wasPurchased ? Color.white : colors.skyText)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(wasPurchased ? SokonePalette.actionBlue : colors.skyBackground, in: Capsule())
                .overlay { Capsule().strokeBorder(wasPurchased ? Color.clear : colors.skyText.opacity(0.5)) }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("買った")
            .accessibilityValue(wasPurchased ? Text("オン") : Text("オフ"))
        }
        .sensoryFeedback(.selection, trigger: wasPurchased)
    }

    // 買いどきはグラフと同じ緑、高値はオレンジで示す
    private func priceVerdict(_ verdict: PriceTrendReference.Verdict)
        -> (title: LocalizedStringKey, symbol: String, color: Color, background: Color) {
        switch verdict {
        case .bottom: return ("底値だよ", "arrow.down.to.line", colors.skyText, colors.skyBackground)
        case .buyTime: return ("買いどき", "tag.fill", colors.buyTimeText, colors.buyTimeBackground)
        case .expensive: return ("高いよ", "arrow.up.right", .orange, Color.orange.opacity(0.14))
        }
    }

    private var priceInputField: some View {
        // 記録の入力・編集とも、計算後の税込支払額から同じテンキーを開く
        let sheetTitle: LocalizedStringKey = record == nil ? "今日の価格" : "この日の価格"
        return PriceKeypadField(input: $input, calculationVersion: $calculationVersion,
                                paymentTotal: (try? calculation.get())?.total,
                                paymentTitle: isEstimate ? "今日の価格（支払額）" : sheetTitle,
                                sheetTitle: sheetTitle,
                                amountFont: isEstimate ? .body : .title2.bold(),
                                // 店舗の測位と並行して価格を入力できるようにする
                                opensAutomatically: recordsPurchase && record == nil && !hasPrice,
                                onOpen: { openedPriceInput = true }) {
            rememberProductPriceSettings()
            if isEstimate { celebrateIfNeeded() }
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        switch preview {
        case .success(let value):
            Section(isEstimate ? "仮入力の結果" : "計算結果") {
                PriceComparison(price: value.taxInclusiveUnitPrice, stats: comparison(),
                                sparkles: showSparkles, isEstimate: isEstimate)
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
                        Button("記録する", systemImage: "plus.circle", action: beginEstimateRecord)
                    }
                    Button("仮入力を消去") { clearEstimate() }
                        .foregroundStyle(.secondary)
                }
            }
        case .failure(let error):
            Section(isEstimate ? "仮入力の結果" : "計算結果") {
                Text(error.localizedDescription).foregroundStyle(.red)
                if isEstimate { Button("仮入力を消去") { clearEstimate() }.foregroundStyle(.secondary) }
            }
        }
    }

    private func selectStore(_ id: UUID) {
        let item = findStore(id)
        guard id == Store.unknownID || item != nil else { return }
        selectedStoreManually = true
        suggestedStoreID = nil
        if item?.archived != true { rememberStoreSelection(id) }
        if id != storeID { preserveSuggestedStorePricing = false }
        applyStore(id, item: item, canUpdateInput: true)
        // 選んだ店舗名をフォームに反映してシートを閉じる
        storePickerRequest = nil
    }

    private func suggestStoreByLocation() async {
        guard recordsPurchase, record == nil, !checkedStoreLocation else { return }
        // 撮影時や手動で選択済みの場合は、自動選択を行わない
        guard !SokoneApp.isTakingScreenshots, !selectedStoreManually else {
            checkedStoreLocation = true
            return
        }
        let location = await StoreLocationRequest.locate(asksPermission: true)
        guard !Task.isCancelled else { return }
        checkedStoreLocation = true
        let activeIDs = Set(stores.lazy.filter { !$0.archived }.map(\.id))
        // 測位の完了を待つ間に選択された店舗は上書きしない
        guard !selectedStoreManually, let location,
              let id = try? StoreLocationHistory.preferredStore(near: location, in: context, including: activeIDs) else { return }
        suggestedStoreID = id
        // 価格入力を先に開いていたら、その計算条件を別店舗にコピーしない
        preserveSuggestedStorePricing = openedPriceInput && id != storeID
        applyStore(id, item: findStore(id), canUpdateInput: !openedPriceInput)
        // 自動選択だけで、キャンセルが必要な変更があった扱いにしない
        initialDraft = Draft(storeID: id, day: initialDraft.day, wasPurchased: initialDraft.wasPurchased,
                             memo: initialDraft.memo, input: openedPriceInput ? initialDraft.input : input,
                             calculationVersion: initialDraft.calculationVersion)
    }

    private func applyStore(_ id: UUID, item: Store?, canUpdateInput: Bool) {
        guard id != storeID else { return }
        let hadTemplate = store?.pricing != nil
        storeID = id
        // 記録用の店舗を選び直しても、すでに比較した価格の条件は保持する
        if canUpdateInput && record == nil && !hasPrice && input.adjustments.allSatisfy({ clean($0.input).isEmpty }) {
            if let template = item?.pricing {
                input.adjustments = template.currentAdjustments
            } else if hadTemplate {
                input.adjustments = PriceInput.standardAdjustments()
            }
        }
    }

    private func rememberStoreSelection(_ id: UUID) {
        // 新規記録で選んだ店舗は、価格を保存しない場合も次回に引き継ぐ
        guard let newProduct else { return }
        let previousStoreID = newProduct.lastSelectedStoreID
        guard previousStoreID != id else { return }
        newProduct.lastSelectedStoreID = id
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
        let rate = input.mode == .automatic ? input.rate : previousRate
        guard previousRate != rate else { return }
        do {
            newProduct.priceTaxRate = rate
            try context.save()
        } catch {
            // 保存に失敗した場合は商品に保持していた設定を戻す
            newProduct.priceTaxRate = previousRate
            self.error = "商品の入力設定を保存できませんでした"
        }
    }

    private func celebrateIfNeeded() {
        guard !celebrated, let result = try? preview.get() else { return }
        guard let bottom = comparison().minimum, result.taxInclusiveUnitPrice < bottom else { return }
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
        guard !isSavingPhoto, editedRecordExists, !isEstimate || preparingRecord else { return }
        guard let product else { return }
        // 編集中にプランが変わった場合も、新しい添付で上限を超えない
        if recordPlans.photoLimit < photos.count {
            let savedIDs = Set(record?.photoReferences.map(\.id) ?? [])
            guard photos.allSatisfy({ savedIDs.contains($0.id) }) else {
                error = String(localized: "写真が現在のプランの上限を超えています。添付を減らしてから保存してください。")
                return
            }
        }
        let store = store
        let selectedStoreID = store?.id ?? Store.unknownID
        do {
            let result = try preview.get()
            let day = RecordDay.key(date)
            // 古い日付の記録も、その日付のまま保存する
            // メモだけの更新は、商品や店舗の件数・並び順に影響しない
            let affectsCatalog = record.map { current in
                current.day != day || current.storeID != selectedStoreID
                    || (current.wasPurchased == true) != wasPurchased
                    || (wasPurchased && current.comparablePrice != result.taxInclusiveUnitPrice)
                    // 容量だけの変更も、商品一覧の買い値欄に反映する
                    || (wasPurchased && current.capacityBreakdown != input.capacityBreakdown(paymentTotal: result.total))
            } ?? true
            // 追加・間引き・店舗設定を一括で保存する
            let savedRecord = try context.performCatalogMutation(affectsCatalog ? .records : []) { mutation -> PriceRecord in
                let savedRecord: PriceRecord
                if let record {
                    let encodedInput = try JSONEncoder().encode(input.selectedInput)
                    mutation.preserve(record)
                    // 別の店舗に修正した記録は、以前の店舗選択の根拠から外す
                    if record.storeID != selectedStoreID { record.storeLocationData = nil }
                    record.storeID = selectedStoreID
                    record.day = day
                    record.inputData = encodedInput
                    try record.setResult(result)
                    record.isDirect = input.mode == .direct
                    record.calculationVersion = calculationVersion
                    savedRecord = record
                } else {
                    savedRecord = try PriceRecord(productID: product.id, storeID: selectedStoreID, day: day,
                                                  input: input, result: result)
                    // 同じ商品で入れ替えに同意している場合だけ、上限で古い記録を削除する
                    try context.insertPriceRecord(savedRecord, plan: recordPlans.plan,
                                                  canReplaceOldest: recordPlans.canReplaceOldest(for: product.id))
                    mutation.preserve(product, \.lastSelectedStoreID)
                    product.lastSelectedStoreID = selectedStoreID
                }
                // 自動計算の入力設定は、価格記録と一緒に店舗へ保存する
                if input.mode == .automatic, let store, !preserveSuggestedStorePricing {
                    let pricingData = try JSONEncoder().encode(input.storePricing(version: calculationVersion))
                    mutation.preserve(store, \.pricingData)
                    store.pricingData = pricingData
                }
                // 確認しただけの価格は購入回数に含めない
                savedRecord.wasPurchased = wasPurchased
                savedRecord.memo = PriceRecord.normalizedMemo(memo)
                savedRecord.photoReferences = photos
                return savedRecord
            }
            // 過去の日付で入力した記録は、自宅などでの整理とみなして場所を学習しない
            if record == nil, !SokoneApp.isTakingScreenshots, RecordDay.key(date) == RecordDay.key(.now) {
                // 新規記録を保存したあと、許可済みの測位で利用履歴を更新する
                let countsAsVote = selectedStoreManually || (selectedStoreID == Store.unknownID && suggestedStoreID == nil)
                let wasSuggested = suggestedStoreID == selectedStoreID
                let recordID = savedRecord.id
                let container = context.container
                Task {
                    await StoreLocationHistory.capture(recordID: recordID, storeID: selectedStoreID,
                                                       countsAsVote: countsAsVote, wasSuggested: wasSuggested, in: container)
                }
            }
            if isEstimate {
                // 店舗設定の保存有無にかかわらず、確定した価格記録を一覧へ通知する
                onRecordSaved(savedRecord)
                clearEstimate(adding: savedRecord)
                didSave = true
            } else {
                dismiss()
            }
        } catch let capacity as RecordCapacityError {
            // 上限を超えた既存データや確認前の履歴は削除せず、入力を保持する
            switch capacity {
            case .needsChoice(let count), .alreadyOverLimit(let count):
                recordPlans.needsChoice(count: count, product: product)
            case .missingOldestRecord:
                self.error = "入れ替える記録を確認できませんでした。もう一度保存してください。"
            }
        } catch {
            self.error = "価格を保存できませんでした。\(error.localizedDescription)"
        }
    }

    private func beginEstimateRecord() {
        guard let product else { return }
        // 仮入力から記録へ進む場合も、記録情報を開く前に上限を確認する
        recordPlans.requestRecordStart(for: product, in: context, onReady: {
            preparingRecord = true
        }, onFailure: {
            error = String(localized: "記録の件数を確認できませんでした")
        })
    }

    private func deleteRecord() {
        guard let record else { return }
        do {
            // 削除が保存されたら記録一覧へ戻る
            try context.deletePriceRecord(record)
            dismiss()
        } catch {
            self.error = "記録を削除できませんでした"
        }
    }

    private func clearEstimate(adding savedRecord: PriceRecord? = nil) {
        // 税区分や入力欄の並びは残し、今回の値だけを消す
        var next = PriceInput()
        next.mode = input.mode
        next.tax = input.tax
        next.rate = input.rate
        next.adjustments = input.storePricing().adjustments
        // 保存直後は一覧への反映を待たず、今回の記録も含めて次の容量を決める
        let updatedHistory = savedRecord.map { records + [$0] } ?? records
        next.comparisonCapacity = PriceRecord.latestPurchasedCapacity(in: updatedHistory)
        input = next
        date = .now
        wasPurchased = false
        memo = ""
        preparingRecord = false
        selectedStoreManually = false
        error = nil
        celebrated = false
        showSparkles = false
        didSave = false
    }
}

// 月初と月末の週を、前月・翌月の日付も含めて表示する
private struct RecordDateCalendar: View {
    let date: Date
    let locale: Locale
    let onSelect: (Date) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    private var colors: SokonePalette { SokonePalette(colorScheme: colorScheme) }
    @State private var firstWeekday = Calendar.autoupdatingCurrent.firstWeekday
    @State private var visibleMonth: Date
    @State private var choosingMonth = false
    @State private var monthSlideEdge: Edge = .trailing
    @ScaledMetric(relativeTo: .body) private var scaledDayHeight: CGFloat = 44
    private var dayHeight: CGFloat { max(44, scaledDayHeight) }

    init(date: Date, locale: Locale, onSelect: @escaping (Date) -> Void) {
        self.date = date
        self.locale = locale
        self.onSelect = onSelect
        _visibleMonth = State(initialValue: RecordDay.calendar.dateInterval(of: .month, for: date)?.start ?? date)
    }

    private var calendar: Calendar {
        var calendar = RecordDay.calendar
        calendar.locale = locale
        // 西暦のまま、週の開始曜日をiOSの設定に合わせる
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private var days: [Date] {
        guard let month = calendar.dateInterval(of: .month, for: visibleMonth),
              let dayCount = calendar.range(of: .day, in: .month, for: visibleMonth)?.count else { return [] }
        let weekday = calendar.component(.weekday, from: month.start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        let weekCount = (leading + dayCount + 6) / 7
        return (0..<(weekCount * 7)).compactMap { index in
            calendar.date(byAdding: .day, value: index - leading, to: month.start)
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            monthHeader
            if choosingMonth {
                monthChoices
            } else {
                weekdayHeader
                    .padding(.vertical, 3)
                    .background(colors.skyBackground, in: RoundedRectangle(cornerRadius: 9))
                ZStack(alignment: .top) {
                    dayGrid
                        .id(visibleMonth)
                        .transition(.asymmetric(
                            insertion: .move(edge: monthSlideEdge),
                            removal: .move(edge: monthSlideEdge == .trailing ? .leading : .trailing)
                        ))
                }
                // 月ごとの週数にかかわらず、6週分の高さを確保する
                .frame(maxWidth: .infinity, minHeight: dayHeight * 6, alignment: .top)
                .clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(monthSwipe)
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // iOSの設定から戻ったときに、開いているカレンダーにも反映する
            if phase == .active {
                firstWeekday = Calendar.autoupdatingCurrent.firstWeekday
            }
        }
    }

    private var calendarColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
    }

    private var weekdayHeader: some View {
        let labels = calendar.veryShortStandaloneWeekdaySymbols
        let start = calendar.firstWeekday - 1
        // 表示順を開始曜日に合わせ、色は元の曜日番号で決める
        let indices = labels.indices.map { (start + $0) % labels.count }
        return LazyVGrid(columns: calendarColumns, spacing: 0) {
            ForEach(indices, id: \.self) { index in
                Text(labels[index])
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(weekdayColor(for: index))
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .accessibilityHidden(true)
            }
        }
    }

    // 日曜は赤、土曜は青、平日は控えめな色で表示する
    private func weekdayColor(for index: Int) -> Color {
        switch index {
        case 0: .red
        case 6: colors.skyText
        default: .primary
        }
    }

    private var dayGrid: some View {
        LazyVGrid(columns: calendarColumns, spacing: 0) {
            ForEach(days, id: \.self) { day in
                dayButton(day)
            }
        }
    }

    // 横方向のスワイプで月を切り替え、縦方向はスクロールに使う
    private var monthSwipe: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                let horizontal = value.translation.width
                let vertical = value.translation.height
                guard 32 <= abs(horizontal), abs(vertical) < abs(horizontal) else { return }
                moveCalendar(by: horizontal < 0 ? 1 : -1)
            }
    }

    // 月タイトルから同じ年の月を選び、矢印で年も切り替えられる
    private var monthHeader: some View {
        HStack(spacing: 0) {
            Button {
                choosingMonth.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(visibleMonth.formatted(choosingMonth ? format.year() : format.year().month(.wide)))
                        .font(.headline).oneLineName()
                    Image(systemName: choosingMonth ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(colors.skyText)
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(choosingMonth ? Text("日付の一覧に戻る") : Text("年と月を変更する"))

            Spacer(minLength: 8)

            SheetStepButton(forward: false, label: choosingMonth ? Text("前年") : Text("前月")) {
                moveCalendar(by: -1)
            }
            SheetStepButton(forward: true, label: choosingMonth ? Text("翌年") : Text("翌月")) {
                moveCalendar(by: 1)
            }
        }
    }

    // スワイプと矢印で同じ月送りを使い、月選択中の矢印は年を切り替える
    private func moveCalendar(by offset: Int) {
        let component: Calendar.Component = choosingMonth ? .year : .month
        guard let target = calendar.date(byAdding: component, value: offset, to: visibleMonth) else { return }
        // 曜日見出しを固定し、日付部分だけを月送りの方向へスライドさせる
        monthSlideEdge = offset < 0 ? .leading : .trailing
        withAnimation(!choosingMonth && !reduceMotion ? .easeInOut(duration: 0.25) : nil) {
            visibleMonth = target
        }
    }

    private var monthChoices: some View {
        let year = calendar.dateComponents([.era, .year], from: visibleMonth)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
            ForEach(1...12, id: \.self) { month in
                let components = DateComponents(era: year.era, year: year.year, month: month, day: 1)
                if let target = calendar.date(from: components) {
                    // 月一覧では、現在表示している月を強調する
                    let visible = calendar.isDate(target, equalTo: visibleMonth, toGranularity: .month)
                    Button {
                        visibleMonth = target
                        choosingMonth = false
                    } label: {
                        Text(target.formatted(format.month(.abbreviated)))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(visible ? Color.white : colors.skyText)
                            .frame(maxWidth: .infinity, minHeight: dayHeight)
                            .background(visible ? SokonePalette.actionBlue : colors.skyBackground,
                                        in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(visible ? .isSelected : [])
                }
            }
        }
    }

    private func dayButton(_ day: Date) -> some View {
        let selected = calendar.isDate(day, inSameDayAs: date)
        let inMonth = calendar.isDate(day, equalTo: visibleMonth, toGranularity: .month)
        // 選択日は塗りつぶし、今日が別の日なら輪郭で示す
        let today = calendar.isDateInToday(day)
        let color: Color = selected ? .white : (today ? colors.skyText : (inMonth ? .primary : .secondary))
        // セルは太字の数字だけにし、読み上げでは年月日と曜日を伝える
        let dayNumber = calendar.component(.day, from: day)
        return Button {
            onSelect(day)
        } label: {
            Text(dayNumber.formatted(.number.locale(locale)))
                .bold()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: dayHeight)
                .background {
                    if selected {
                        Circle().inset(by: 2).fill(SokonePalette.actionBlue)
                    } else if today {
                        Circle().inset(by: 2).stroke(colors.skyText, lineWidth: 1.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(format.year().month(.wide).day().weekday(.wide)))
        .accessibilityValue(today ? Text("今日") : Text(""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var format: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }
}
