//
//  価格と値引きのテンキーシート
//  支払額を見ながら同じテンキーで項目を切り替える
//

import SwiftUI

// スワイプで閉じた場合も、シートの最後の入力を閉じた後に反映する
private final class PriceKeypadSession {
    var initialTax: TaxBasis?
    var confirmedInput: PriceInput?
}

struct PriceKeypadField: View {
    private struct KeypadRequest: Identifiable {
        let id = UUID()
        let input: PriceInput
        let calculationVersion: Int
    }

    @Binding var input: PriceInput
    @Binding var calculationVersion: Int
    let paymentTotal: Decimal?
    // 仮入力と買い値の記録で、同じ支払額欄にそれぞれの画面名を使う
    var paymentTitle: LocalizedStringKey = "今日の価格（支払額）"
    var sheetTitle: LocalizedStringKey = "今日の価格"
    var amountFont: Font = .body
    var opensAutomatically = false
    var onOpen: () -> Void = {}
    let onConfirm: () -> Void
    @AppStorage("priceKeypadTaxBasis") private var preferredTaxBasis: TaxBasis = .excluding
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var keypadRequest: KeypadRequest?
    @State private var checkedInitialPresentation = false
    @State private var keypadDetent: PresentationDetent = .custom(PriceKeypadLayout.self)
    @State private var sheetSession = PriceKeypadSession()

    // 小さい画面や大きな文字設定では、入力欄を優先して最初から最大まで開く
    private var opensExpanded: Bool { UIScreen.main.bounds.height <= 700 || dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        // 記録フォームで計算した税込支払額をそのまま使う
        let amount = paymentTotal.map(yen)
        let capacityDetail = paymentTotal.flatMap { input.capacityBreakdown(paymentTotal: $0) }
        return Button(action: openSheet) {
            // 大きな文字で2行に分かれたときも、金額は右端にそろえる
            AZAdaptiveControlRow {
                Text(paymentTitle)
            } control: {
                if let amount {
                    VStack(alignment: .trailing, spacing: 1) {
                        decimalText(amount)
                            .font(amountFont)
                            .foregroundStyle(Color.accentColor)
                        // 容量を入力した記録だけ、価格の直下に参考値を表示する
                        if let capacityDetail { CapacityPriceCaption(text: capacityDetail) }
                    }
                    .monospacedDigit()
                } else {
                    // 金額が空のときは、編集できることが伝わるアイコンと案内を出す
                    Label("金額を入れる", systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .oneLineName()
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .background {
            if opensAutomatically && !checkedInitialPresentation {
                // 親画面の表示が完了した直後に一度だけ開く
                PriceKeypadAppearanceObserver {
                    guard !checkedInitialPresentation else { return }
                    openSheet()
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .sheet(item: $keypadRequest, onDismiss: applySheetInput) { request in
            PriceKeypadSheet(input: request.input, calculationVersion: request.calculationVersion, title: sheetTitle) { draft in
                sheetSession.confirmedInput = draft
            }
            .presentationDetents(opensExpanded ? [.large] : [.custom(PriceKeypadLayout.self), .large],
                                 selection: $keypadDetent)
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
        }
    }

    private func openSheet() {
        guard keypadRequest == nil else { return }
        // 自動表示とタップで同じ初期の高さを使う
        onOpen()
        checkedInitialPresentation = true
        keypadDetent = opensExpanded ? .large : .custom(PriceKeypadLayout.self)
        // 初期の価格と税区分を確定してから、シートを開く
        let draft = initialSheetInput
        sheetSession.initialTax = draft.tax
        sheetSession.confirmedInput = nil
        keypadRequest = KeypadRequest(input: draft, calculationVersion: calculationVersion)
    }

    private func applySheetInput() {
        guard let draft = sheetSession.confirmedInput else { return }
        sheetSession.confirmedInput = nil
        // シートの閉じ方にかかわらず、同じ税区分と計算方式でフォームに反映する
        if draft.mode == .automatic && draft.tax != sheetSession.initialTax {
            preferredTaxBasis = draft.tax
        }
        calculationVersion = PriceCalculator.currentVersion
        input = draft
        onConfirm()
    }

    private var initialSheetInput: PriceInput {
        // 入力済みの金額は入力時の税区分で開き、新しい入力に共通設定を使う
        var draft = input
        if clean(draft.price).isEmpty { draft.tax = preferredTaxBasis }
        return draft
    }
}

// 画面遷移が終わってから価格シートを開くため、UIKitの表示完了を監視する
private struct PriceKeypadAppearanceObserver: UIViewControllerRepresentable {
    let onAppear: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onAppear = onAppear
    }

    final class Controller: UIViewController {
        var onAppear: (() -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onAppear?()
        }
    }
}

private enum PriceKeypadLayout: CustomPresentationDetent {
    // 初期のシート高さを見積もるための行高。展開時の行高には上限を設けない
    static let initialRowHeight: CGFloat = 54
    static let minimumRowHeight: CGFloat = 44
    static let cellSpacing: CGFloat = 3
    static let keypadSpacing: CGFloat = 6
    static let keypadRows: CGFloat = 5
    static let verticalPadding: CGFloat = 6

    static var verticalGaps: CGFloat { keypadRows * keypadSpacing + 2 * verticalPadding }

    static func height(in context: Context) -> CGFloat? {
        // 入力セルとテンキーが収まる高さを見積もる
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(context.dynamicTypeSize))
        let rowHeight = max(initialRowHeight, UIFontMetrics(forTextStyle: .body).scaledValue(for: initialRowHeight, compatibleWith: traits))
        let headerAllowance: CGFloat = 68
        let required = headerAllowance + (7 + keypadRows) * rowHeight + 6 * cellSpacing + verticalGaps

        // 標準の入力セル6行とテンキーを優先し、余裕があれば背後の商品名を見せる
        let productNameAllowance: CGFloat = 132
        let minimum = headerAllowance + (6 + keypadRows) * minimumRowHeight + 5 * cellSpacing + verticalGaps
        let maximumInitialHeight = max(minimum, context.maxDetentValue - productNameAllowance)
        return min(required.rounded(.up), maximumInitialHeight, context.maxDetentValue)
    }
}

// 値札の税区分を見間違えないよう、標準のセグメントより大きな文字で切り替える
private struct TaxBasisSelector: View {
    let selection: TaxBasis
    let onSelect: (TaxBasis) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(TaxBasis.allCases, id: \.self) { basis in
                let selected = basis == selection
                Button {
                    onSelect(basis)
                } label: {
                    Text(basis.rawValue)
                        .font(.body.weight(selected ? .bold : .semibold))
                        .foregroundStyle(selected ? Color.black : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .frame(minHeight: 36)
                        .background(selected ? Color.white : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.1), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("価格の税区分")
    }
}

private struct PriceInputRow: Layout {
    private let spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width } + spacing * CGFloat(max(0, subviews.count - 1))
        let frames = frames(in: width, subviews: subviews)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(in: bounds.width, subviews: subviews)
        let originY = bounds.midY - (frames.map(\.maxY).max() ?? 0) / 2
        for index in frames.indices {
            let frame = frames[index]
            let trailing = index == frames.count - 1
            subviews[index].place(at: CGPoint(x: bounds.minX + (trailing ? frame.maxX : frame.minX), y: originY + frame.minY),
                                  anchor: trailing ? .topTrailing : .topLeading,
                                  proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    private func frames(in width: CGFloat, subviews: Subviews) -> [CGRect] {
        guard let amount = subviews.last else { return [] }
        let labels = subviews.dropLast()
        let idealWidths = labels.map { $0.sizeThatFits(.unspecified).width }
        let minimumWidths = zip(labels, idealWidths).map { $0.priority == 0 ? $1 * 0.65 : $1 }
        let idealAmount = amount.sizeThatFits(.unspecified).width
        let labelMinimum = minimumWidths.reduce(0, +)
        let available = width - spacing * CGFloat(labels.count)

        // 横幅が極端に狭い場合は、各項目に1行分の幅を渡す
        if available < labelMinimum + idealAmount * 0.65 {
            var y: CGFloat = 0
            return subviews.indices.map { index in
                let subview = subviews[index]
                let measured = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
                defer { y += measured.height + spacing }
                return CGRect(x: 0, y: y, width: width, height: measured.height)
            }
        }

        // 見出しと係数の幅を縮めてから、右端の金額を縮める
        let amountWidth = min(idealAmount, available - labelMinimum)
        let adjustableWidth = idealWidths.reduce(0, +) - labelMinimum
        let remaining = available - amountWidth - labelMinimum
        let fraction = adjustableWidth == 0 ? 1 : min(1, remaining / adjustableWidth)
        let labelWidths = zip(minimumWidths, idealWidths).map { $0 + fraction * ($1 - $0) }
        let widths = labelWidths + [amountWidth]
        let heights = zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
        let height = heights.max() ?? 0
        let amountX = width - amountWidth
        return widths.indices.map { index in
            let cellWidth = widths[index]
            let x: CGFloat
            if index == widths.count - 1 {
                x = amountX
            } else if index == 1 {
                // 中央欄は両隣と重ならない範囲で中央に置く
                x = min(max((width - cellWidth) / 2, widths[0] + spacing), amountX - spacing - cellWidth)
            } else {
                x = 0
            }
            return CGRect(x: x, y: (height - heights[index]) / 2, width: cellWidth, height: heights[index])
        }
    }
}

private struct PriceKeypadSheet: View {
    // 空欄は画面に表示せず、読み上げには「未入力」を使う
    private var emptyValue: String { String(localized: "未入力") }

    private enum HelpTopic: Hashable {
        case priceInput
        case capacity
    }

    private enum Field: String, CaseIterable {
        case price = "表示価格"
        case points = "ポイント値引き"
        case reduction = "値引き（金額やポイント）"
        case discount = "％値引き"
        case taxRate = "税率"
        case payment = "実質価格（税込）"
        case capacity = "容量"

        var step: PriceCalculationStep? {
            switch self {
            case .points: .points
            case .reduction: .reduction
            case .discount: .discount
            case .taxRate: .tax
            case .price, .payment, .capacity: nil
            }
        }

        var kind: AdjustmentKind? { step?.kind }

        /// 行の表示名。補足の括弧書きは一回り小さくする
        var title: Text {
            switch self {
            case .reduction: Text("値引き") + Text("（金額やポイント）").textScale(.secondary)
            case .payment: Text("実質価格") + Text("（税込）").textScale(.secondary)
            default: Text(LocalizedStringKey(rawValue))
            }
        }

        // 税率と値引率はそれぞれの上限、金額には手入力の上限を使う
        var maximumInput: Decimal {
            switch self {
            case .discount: PriceEntryLimits.maximumDiscount
            case .taxRate: Decimal(PriceEntryLimits.maximumTaxRate)
            default: PriceEntryLimits.maximumInput
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft: PriceInput
    @State private var taxRateInput: String
    @State private var selected: Field
    @State private var replace = true
    @State private var dragID = UUID().uuidString
    @State private var dropTarget: Field?
    @State private var helpTopic: HelpTopic?
    @State private var paymentNotesHeight: CGFloat = 0
    @State private var calculationCache = LastComputedValue<PriceCalculationRequest, Result<PriceResult, Error>>()
    private let title: LocalizedStringKey
    let onDraftChange: (PriceInput?) -> Void

    init(input: PriceInput, calculationVersion: Int, title: LocalizedStringKey, onDraftChange: @escaping (PriceInput?) -> Void) {
        // 入力中はシート内で編集し、閉じてから呼び出し元へ反映する
        var draft = input
        draft.updateCalculationRules(from: calculationVersion)
        draft.taxOverride = nil
        _draft = State(initialValue: draft)
        _taxRateInput = State(initialValue: input.mode == .direct ? "" : String(input.rate))
        _selected = State(initialValue: input.mode == .direct ? .payment : .price)
        self.title = title
        self.onDraftChange = onDraftChange
    }

    private var calculationRows: [Field] {
        // ポイント値引きは「値引き（金額やポイント）」にまとめた。値が入った旧記録だけ行を残す
        draft.keypadCalculationOrder.compactMap { step in Field.allCases.first { $0.step == step } }
            .filter { $0 != .points || !value(for: .points).isEmpty }
    }

    private var fields: [Field] {
        [.price] + calculationRows + [.payment, .capacity]
    }

    // 金額と容量は同じ小数入力の桁数を使う
    private var isPriceField: Bool { selected == .price || selected == .payment }
    private var acceptsDecimal: Bool { isPriceField || selected == .discount || selected == .capacity }

    private var taxRate: Int? {
        guard let rate = yenInput(taxRateInput), rate <= PriceEntryLimits.maximumTaxRate else { return nil }
        return rate
    }

    private var isDirect: Bool { draft.mode == .direct }
    private var canConfirm: Bool {
        !paymentExceedsLimit && rateError == nil
    }

    private var rateError: String? {
        guard !isDirect else { return nil }
        // 入力途中の0は許し、確定時に値引率の下限を確認する
        if taxRate == nil { return "税率は0〜30％の整数で入力してください" }
        let discount = value(for: .discount)
        if !discount.isEmpty && !PriceEntryLimits.allowsInput(discount, minimum: PriceEntryLimits.minimumDiscount,
                                                             maximum: PriceEntryLimits.maximumDiscount, decimal: true) {
            return "％値引きは0.1〜99.9％で入力してください"
        }
        return nil
    }

    private var paymentExceedsLimit: Bool {
        // 自動計算した支払額には、手入力とは別の上限を適用する
        (try? calculation.get()).map { PriceEntryLimits.maximumPayment < $0.total } ?? false
    }

    private var calculationInput: PriceInput {
        var input = draft
        // 小数点まで入力した状態で閉じても、その前の金額で計算・保存する
        if input.price.last == "." { input.price.removeLast() }
        if input.directPrice.last == "." { input.directPrice.removeLast() }
        if let capacity = input.comparisonCapacity {
            let number = capacity.last == "." ? String(capacity.dropLast()) : capacity
            input.comparisonCapacity = unsignedDecimal(number).map { 0 < $0 } == true ? number : nil
        }
        if let taxRate { input.rate = taxRate }
        if let index = input.basicAdjustmentIndex(for: .percentage), input.adjustments[index].input.last == "." {
            input.adjustments[index].input.removeLast()
        }
        return input
    }

    private var calculation: Result<PriceResult, Error> {
        if let rateError { return .failure(PriceError.message(rateError)) }
        // 税額、値引額、実質価格と入力チェックで同じ計算結果を使う
        let request = PriceCalculationRequest(input: calculationInput)
        return calculationCache.value(for: request) { request.evaluate() }
    }

    var body: some View {
        let confirmableInput = canConfirm ? calculationInput : nil
        NavigationStack {
            GeometryReader { geometry in
                let height = rowHeight(in: geometry.size.height)
                VStack(spacing: PriceKeypadLayout.keypadSpacing) {
                    scrollableInputRows(cellHeight: height)
                    priceKeypad(rowHeight: height)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, PriceKeypadLayout.verticalPadding)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    closeButton(enabled: confirmableInput != nil)
                }
                // テンキーを打つ右手からも閉じられるよう、右上にも同じボタンを置く
                ToolbarItem(placement: .topBarTrailing) {
                    closeButton(enabled: confirmableInput != nil)
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 2) {
                        Text(title)
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityAddTraits(.isHeader)
                        Button {
                            helpTopic = .priceInput
                        } label: {
                            Image(systemName: "questionmark.circle")
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("価格入力のヘルプ")
                    }
                }
            }
            .navigationDestination(item: $helpTopic) { topic in
                // 戻っても同じ入力値と選択欄を使う
                switch topic {
                case .priceInput:
                    HelpTextPage(title: "価格入力のヘルプ", text: helpText)
                case .capacity:
                    HelpTextPage(title: "容量のヘルプ", text: capacityHelpText)
                }
            }
        }
        .interactiveDismissDisabled(confirmableInput == nil)
        .onChange(of: confirmableInput, initial: true) { _, draft in onDraftChange(draft) }
        // 背後の画面を透過させず、入力欄と数値を読みやすくする
        .opaqueSheetBackground()
    }

    private func closeButton(enabled: Bool) -> some View {
        Button(action: closeSheet) {
            Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
        }
        .disabled(!enabled)
    }

    private var helpText: LocalizedStringKey {
        """
        **入力手順**
        表示価格の「税抜」か「税込」を選び、値札の金額を入力します。表示価格と実質価格は小数第2位まで入力できます。必要な値引きと消費税率を入力してください。「次へ」で入力欄を切り替えます。容量は任意で、入力すると実質価格を容量で割った値を表示します。容量で「次へ」を押すか、下矢印でシートを閉じると入力内容が反映されます。

        **計算順**
        値引きや消費税のセルを長押しして上下に移動すると、計算順が変わります。上から順に計算し、消費税のセルで税を加えます。「税込」を選んだ場合も、入力した税率でいったん税抜額に戻してから計算します。

        **店舗とレシートで確認**
        計算順は店舗や値引きの条件によって異なります。値札や値引きの案内を確認し、順番が分からない場合は店舗にお問い合わせください。表示する支払額は目安です。実際の支払額はレジまたはサービス窓口で確認してください。会計後はレシートでもご確認ください。
        """
    }

    private func rowHeight(in availableHeight: CGFloat) -> CGFloat {
        // 実寸から行間を引き、価格セルとテンキーの全段に高さを均等に配分する
        let inputRows = CGFloat(fields.count)
        let available = availableHeight - PriceKeypadLayout.verticalGaps
            - (inputRows - 1) * PriceKeypadLayout.cellSpacing - paymentNotesHeight
        return max(PriceKeypadLayout.minimumRowHeight, available / (inputRows + PriceKeypadLayout.keypadRows))
    }

    private var capacityHelpText: LocalizedStringKey {
        """
        **容量の入力**
        容量が変わる商品を比較できます。内容量や本数、個数を数字だけで入力します。入力は任意です。同じ商品を比べるときは、毎回同じ単位で入力してください。

        **換算結果の見方**
        実質価格540円で、250gの商品なら「250」を入力します。「÷ 250 = 2.16円」と表示され、1gあたり2.16円と分かります。6本入りなら「6」を入力すると、1本あたりの金額が分かります。

        容量で割った値は比較用の表示です。保存する価格やグラフ、「買いどき」の計算には元の価格を使います。
        """
    }

    private func scrollableInputRows(cellHeight: CGFloat) -> some View {
        // 大きな文字などで収まらない場合も、入力欄だけをスクロールできる
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: PriceKeypadLayout.cellSpacing) {
                        priceCell(height: cellHeight).id(Field.price)
                        ForEach(calculationRows, id: \.self) { field in
                            reorderableRow(field, height: cellHeight).id(field)
                        }
                        paymentTotal(height: cellHeight).id(Field.payment)
                        capacityRow(height: cellHeight).id(Field.capacity)
                    }
                    // 注意文の分を先に確保し、セルやキーの間に空きができないようにする
                    VStack(spacing: 0) { paymentNotes }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { paymentNotesHeight = $0 }
                }
            }
            .onChange(of: selected, initial: true) { _, field in
                scroll.scrollTo(field)
            }
        }
    }

    private func priceKeypad(rowHeight: CGFloat) -> some View {
        NumericKeypad(decimalKeyEnabled: acceptsDecimal && (replace || !value(for: selected).contains(".")),
                      trailingKey: .next(disabled: selected == .capacity && !canConfirm),
                      onClear: clearSelectedField,
                      fixedKeyHeight: rowHeight,
                      keySpacing: PriceKeypadLayout.keypadSpacing,
                      onKey: enter)
    }

    private func priceCell(height: CGFloat) -> some View {
        let amount = enteredPriceDisplay(.price)
        return selectorRow(.price, value: amount ?? emptyValue, hasAmount: amount != nil, height: height) {
            if !isDirect || selected == .price {
                TaxBasisSelector(selection: draft.tax, onSelect: setTaxBasis)
            }
        }
    }

    private func taxCell(height: CGFloat) -> some View {
        let active = selected == .taxRate
        let rate = displayValue(.taxRate)
        let amount = (try? calculation.get())?.taxAmount
        let taxDisplay = amount.map { yenWithCents($0) } ?? emptyValue
        return Button {
            select(.taxRate)
        } label: {
            priceInputRow {
                calculationLabel("消費税", symbol: "plus")
                if !isDirect || active {
                    inputValue(rate == emptyValue ? emptyValue : "税率 \(rate)", active: active,
                               hasAmount: rate != emptyValue)
                }
                inputValue(taxDisplay, active: false, hasAmount: amount != nil)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: height)
            .background(cellBackground(active), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("消費税")
        .accessibilityValue(!isDirect || active ? "税率 \(rate)、税額 \(taxDisplay)" : taxDisplay)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func priceInputRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        // 極端に狭い場合も、各項目の文字列自体は1行で表示する
        PriceInputRow() { content() }
            .lineLimit(1)
            .minimumScaleFactor(0.25)
    }

    private func selectorRow<Selector: View>(
        _ field: Field, value: String, hasAmount: Bool, height: CGFloat, @ViewBuilder selector: () -> Selector
    ) -> some View {
        let active = selected == field
        let number = inputValue(value, active: active, hasAmount: hasAmount)
            .allowsHitTesting(false).accessibilityHidden(true)
        let control = selector().layoutPriority(1)
        return priceInputRow {
            Text(field.rawValue).allowsHitTesting(false).accessibilityHidden(true)
            control
            number
        }
        .padding(.horizontal, 10)
        .frame(minHeight: height)
        // セレクタは独立して操作でき、周囲をタップすると数値入力に切り替わる
        .background {
            Button {
                select(field)
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(field.rawValue)
            .accessibilityValue(value)
            .accessibilityAddTraits(active ? .isSelected : [])
        }
        .background(cellBackground(active), in: RoundedRectangle(cornerRadius: 10))
    }

    private func cellBackground(_ active: Bool) -> Color {
        // 入力中の行は、並べ替えの選択中ボタンと同じ空色で示す
        let colors = SokonePalette(colorScheme: colorScheme)
        return active ? colors.skySelection : colors.controlSurface
    }

    private func fieldButton(_ field: Field, height: CGFloat) -> some View {
        let active = field == selected
        let canEnter = fields.contains(field)
        let value = displayValue(field)
        let discount = field == .discount ? discountDisplay : nil
        let taxBasis = field.kind.flatMap { draft.basicAdjustmentIndex(for: $0) }.map { draft.adjustments[$0].tax }
        let spokenValue: String
        if let discount {
            spokenValue = "\(value)、値引額 \(discount)"
        } else if let taxBasis, taxBasis == .including, value != emptyValue {
            spokenValue = "\(value)（\(taxBasis.rawValue)）"
        } else {
            spokenValue = value
        }
        return Button {
            select(field)
        } label: {
            priceInputRow {
                calculationLabel(field.title, symbol: "minus")
                // ％値引きの行だけ中央に率を表示する
                if field == .discount {
                    inputValue(value, active: active, hasAmount: value != emptyValue)
                }
                inputValue(discount ?? value, active: discount == nil && active,
                           hasAmount: discount.map { $0 != emptyValue } ?? (yenInput(self.value(for: field)) != nil))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: height)
            .background(cellBackground(active), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canEnter)
        .accessibilityLabel(field.rawValue)
        .accessibilityValue(spokenValue)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // 値引き・税・支払額の記号は同じ色と太さで揃える
    private func calculationLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        calculationLabel(Text(title), symbol: symbol)
    }

    private func calculationLabel(_ title: Text, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 18)
                .accessibilityHidden(true)
            title.lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    @ViewBuilder
    private func reorderableRow(_ field: Field, height: CGFloat) -> some View {
        let row = Group {
            if field == .taxRate { taxCell(height: height) } else { fieldButton(field, height: height) }
        }

        // 税抜・税込のどちらでも、長押しで値引きと税の計算順を変えられる
        row
            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 10))
            .draggable(dragID + field.rawValue)
            .accessibilityAdjustableAction { direction in
                guard let index = calculationRows.firstIndex(of: field) else { return }
                let next = direction == .increment ? index + 1 : index - 1
                guard calculationRows.indices.contains(next) else { return }
                move(field, to: calculationRows[next])
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(dropTarget == field ? Color.accentColor : .clear, lineWidth: 2)
                    .allowsHitTesting(false)
            }
            .dropDestination(for: String.self) { values, _ in
                guard let value = values.first, value.hasPrefix(dragID),
                      let source = Field(rawValue: String(value.dropFirst(dragID.count))) else { return false }
                return move(source, to: field)
            } isTargeted: { targeted in
                if targeted { dropTarget = field }
                else if dropTarget == field { dropTarget = nil }
            }
    }

    @discardableResult
    private func move(_ source: Field, to target: Field) -> Bool {
        guard source != target, let step = source.step, let destination = target.step else { return false }
        withAnimation {
            draft.moveKeypadStep(step, to: destination)
        }
        return true
    }

    private func inputValue(_ value: String, active: Bool, hasAmount: Bool = false) -> some View {
        // 入力先だけを強調し、選択状態が変わっても数値の位置を保つ
        let color: Color = active ? .black : (hasAmount ? .primary : .secondary)
        return Group {
            if value == emptyValue {
                // 空欄でも値の位置と入力中の背景を保つ
                Color.clear
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
            } else {
                decimalText(value)
                    .monospacedDigit()
                    .foregroundStyle(color)
            }
        }
        // 選択中のカプセルは空欄でも入力位置が分かる大きさにする
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minWidth: active ? 48 : nil, minHeight: active ? 32 : nil)
        .background(active ? Color.white : Color.clear, in: Capsule())
    }

    private func paymentTotal(height: CGFloat) -> some View {
        let active = selected == .payment
        let total = (try? calculation.get()).map { yen($0.total) }
        let entered = enteredPriceDisplay(.payment)
        // 直接入力を始めるまでは、選択中も計算済みの支払額を表示する
        let amount = (active ? entered ?? total : total) ?? emptyValue
        // 旧記録の直接入力では、編集している額がポイント払い後の残額であることを示す
        let title: Text = active && isDirect && draft.directAfterPoints ? Text("ポイント払い後") : Field.payment.title
        // 計算結果と確定した税込額の入力を同じ行に置く
        return Button {
            select(.payment)
        } label: {
            priceInputRow {
                calculationLabel(title, symbol: "equal")
                inputValue(amount, active: active, hasAmount: entered != nil || total != nil)
                    .font(.title2.bold())
            }
            .padding(.horizontal, 10)
            .frame(minHeight: height)
            .background(cellBackground(active), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(amount)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func capacityRow(height: CGFloat) -> some View {
        let active = selected == .capacity
        let capacity = value(for: .capacity)
        let result = (try? calculation.get()).flatMap { calculationInput.pricePerCapacity(paymentTotal: $0.total) }
        let resultText = result.map(yen) ?? emptyValue
        return priceInputRow {
            HStack(spacing: 4) {
                calculationLabel("容量", symbol: "divide")
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                panelHelpButton("容量のヘルプ") { helpTopic = .capacity }
            }
            inputValue(capacity.isEmpty ? emptyValue : capacity, active: active, hasAmount: !capacity.isEmpty)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            inputValue(resultText, active: false, hasAmount: result != nil)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: height)
        // ヘルプと入力欄を別のボタンにし、ヘルプを開いても入力先を変えない
        .background {
            Button { select(.capacity) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("容量")
            .accessibilityValue(capacity.isEmpty ? emptyValue : "\(capacity) = \(resultText)")
            .accessibilityAddTraits(active ? .isSelected : [])
        }
        .background(cellBackground(active), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var paymentNotes: some View {
        // 注意文をセルの後ろにまとめ、セル同士の間隔を揃える
        if let rateError {
            Text(rateError).font(.caption).foregroundStyle(.red).padding(.horizontal, 10)
        } else if paymentExceedsLimit {
            Text(PriceEntryLimits.paymentLimitMessage).font(.caption).foregroundStyle(.red).padding(.horizontal, 10)
        } else if !(isDirect ? draft.directPrice : draft.price).isEmpty, case .failure(let error) = calculation {
            Text(error.localizedDescription).font(.caption).foregroundStyle(.red).padding(.horizontal, 10)
        } else if !isDirect && hasOtherReductions {
            Text("詳細欄の値引きも支払額に反映します").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
        }
    }

    private var hasOtherReductions: Bool {
        let basic = Set(Field.allCases.compactMap { $0.kind }.compactMap { draft.basicAdjustmentIndex(for: $0) })
        return draft.adjustments.indices.contains { !basic.contains($0) && draft.adjustments[$0].kind.isReduction && !draft.adjustments[$0].input.isEmpty }
    }

    private var discountDisplay: String {
        guard let index = draft.basicAdjustmentIndex(for: .percentage),
              let result = try? calculation.get(),
              let line = result.lines.first(where: { $0.adjustmentID == draft.adjustments[index].id }) else { return emptyValue }
        return yenWithCents(-line.amount)
    }

    private func displayValue(_ field: Field) -> String {
        if field == .taxRate { return taxRateInput.isEmpty ? emptyValue : "\(taxRateInput)%" }
        let value = value(for: field)
        // 入力がないときも、％値引きの欄だと分かるように単位を表示する
        if field == .discount {
            return value.isEmpty ? emptyValue : "\(value)%"
        }
        return yenInput(value).map { yen($0) } ?? emptyValue
    }

    private func enteredPriceDisplay(_ field: Field) -> String? {
        let amount = value(for: field)
        // 編集中は末尾の小数点や0も表示し、入力した桁が分かるようにする
        if selected == field && !replace && amount.contains(".") { return amount + "円" }
        return priceInput(amount).map { yen($0) }
    }

    private func value(for field: Field) -> String {
        if field == .payment { return isDirect ? draft.directPrice : "" }
        if field == .capacity { return draft.comparisonCapacity ?? "" }
        guard !isDirect else { return "" }
        switch field {
        case .price: return draft.price
        case .taxRate: return taxRateInput
        default:
            guard let kind = field.kind, let index = draft.basicAdjustmentIndex(for: kind) else { return "" }
            return draft.adjustments[index].input
        }
    }

    private func update(_ amount: String) {
        if selected == .capacity {
            draft.comparisonCapacity = amount.isEmpty ? nil : amount
            return
        }
        if selected == .payment {
            // 選択しただけでは消さず、支払額の入力を始めた時点で切り替える
            if !isDirect {
                guard !amount.isEmpty else { return }
                clearAutomaticAmounts()
                taxRateInput = ""
                draft.directAfterPoints = false
                draft.directRedeemed = ""
                draft.directEarned = ""
                draft.mode = .direct
            }
            draft.directPrice = amount
            return
        }
        if isDirect {
            guard !amount.isEmpty else { return }
            startAutomaticEntry()
        }
        switch selected {
        case .price: draft.price = amount
        case .taxRate: taxRateInput = amount
        default:
            guard let kind = selected.kind else { return }
            if let index = draft.basicAdjustmentIndex(for: kind) {
                // 数値を編集しても、並べ替えで決めた税区分を引き継ぐ
                draft.adjustments[index].input = amount
            } else if !amount.isEmpty {
                var row = Adjustment(kind, tax: .excluding)
                row.input = amount
                // 新しい金額欄は％値引きの前に置き、入力済みの明細は並べ替えない
                if kind != .percentage, let rate = draft.basicAdjustmentIndex(for: .percentage) {
                    draft.adjustments.insert(row, at: rate)
                } else {
                    draft.adjustments.append(row)
                }
            }
        }
    }

    private func clearAutomaticAmounts() {
        // 値引きの設定と並び順を保ち、金額だけを空欄にする
        draft.price = ""
        draft.taxOverride = nil
        for index in draft.adjustments.indices {
            draft.adjustments[index].input = ""
        }
    }

    private func startAutomaticEntry() {
        guard isDirect else { return }
        // 上の欄に入力し直すと、空欄から自動計算を再開する
        clearAutomaticAmounts()
        taxRateInput = String(draft.rate)
        draft.mode = .automatic
    }

    private func setTaxBasis(_ basis: TaxBasis) {
        startAutomaticEntry()
        draft.tax = basis
        // 表示価格の入力中は、税区分を切り替えても次の数字を追加入力できるようにする
        if selected != .price { select(.price) }
    }

    private func select(_ field: Field) {
        selected = field
        replace = true
    }

    private func next() {
        let order = fields
        guard let index = order.firstIndex(of: selected) else { return }
        // 容量まで進んだら、下矢印と同じ処理でシートを閉じる
        if index == order.count - 1 {
            closeSheet()
        } else {
            select(order[index + 1])
        }
    }

    private func closeSheet() {
        guard canConfirm else { return }
        onDraftChange(calculationInput)
        dismiss()
    }

    private func clearSelectedField() {
        // 税率だけは空欄にせず、0％で再計算できるようにする
        replace = true
        update(selected == .taxRate && !isDirect ? "0" : "")
    }

    private func enter(_ key: NumericKeypadKey) {
        switch key {
        case .digit(let digit): append(String(digit))
        case .auxiliary(let digits): append(digits)
        case .delete:
            replace = false
            update(String(value(for: selected).dropLast()))
        case .next: next()
        case .toggleSign: break
        }
    }

    private func append(_ digits: String) {
        let current = value(for: selected)
        let base = replace || (current == "0" && digits != ".") ? "" : current
        let combined: String
        if digits == "." {
            guard acceptsDecimal, !base.contains(".") else { return }
            combined = base.isEmpty ? "0." : base + "."
        } else {
            combined = base.isEmpty && digits == "00" ? "0" : base + digits
        }
        // 金額は小数第2位と入力上限を確認し、収まる場合だけ反映する
        let allowed = isPriceField || selected == .capacity
            ? PriceEntryLimits.allowsPriceInput(combined)
            : PriceEntryLimits.allowsInput(combined, maximum: selected.maximumInput, decimal: acceptsDecimal)
        guard allowed else { return }
        replace = false
        update(combined)
    }
}
