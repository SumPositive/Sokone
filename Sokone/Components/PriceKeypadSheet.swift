//
//  価格と値引きのテンキーシート
//  支払額を見ながら同じテンキーで項目を切り替える
//

import SwiftUI

struct PriceKeypadField: View {
    @Binding var input: PriceInput
    @Binding var calculationVersion: Int
    var showsPaymentTotal = false
    // 仮入力と買い値の記録で、同じ支払額欄にそれぞれの画面名を使う
    var paymentTitle: LocalizedStringKey = "今日の価格（支払額）"
    var sheetTitle: LocalizedStringKey = "今日の価格"
    let onConfirm: () -> Void
    @AppStorage("priceKeypadTaxBasis") private var preferredTaxBasis: TaxBasis = .excluding
    @State private var showing = false

    var body: some View {
        let direct = input.mode == .direct
        let enteredAmount = direct ? input.directPrice : input.price
        let title: LocalizedStringKey
        let amount: String?
        if showsPaymentTotal {
            // 比較画面では値札の金額ではなく、計算後の税込支払額を表示する
            title = paymentTitle
            amount = (try? PriceCalculator.calculate(input, version: calculationVersion)).map { yen($0.total) }
        } else {
            title = direct ? "支払額（税込）" : "表示価格（\(input.tax.rawValue)）"
            amount = yenInput(enteredAmount).map { yen($0) }
        }
        return Button {
            showing = true
        } label: {
            LabeledContent(title) {
                (amount.map(decimalText) ?? Text("入力 円"))
                    .monospacedDigit()
                    .foregroundStyle(amount == nil ? Color.secondary : Color.accentColor)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) {
            let initial = initialSheetInput
            PriceKeypadSheet(input: initial, calculationVersion: calculationVersion, title: sheetTitle) { draft in
                // 税区分は全商品で共有する
                if draft.mode == .automatic && draft.tax != initial.tax {
                    preferredTaxBasis = draft.tax
                }
                // このシートで確定した価格は、比較と保存でも同じ計算方式を使う
                calculationVersion = PriceCalculator.currentVersion
                input = draft
                showing = false
                onConfirm()
            }
            .presentationDetents([.custom(PriceKeypadLayout.self)])
            .presentationDragIndicator(.visible)
        }
    }

    private var initialSheetInput: PriceInput {
        // 入力済みの金額は入力時の税区分で開き、新しい入力に共通設定を使う
        var draft = input
        if showsPaymentTotal && clean(draft.price).isEmpty { draft.tax = preferredTaxBasis }
        return draft
    }
}

private enum PriceKeypadLayout: CustomPresentationDetent {
    static let cellHeight: CGFloat = 44
    static let cellSpacing: CGFloat = 3
    static let keypadSpacing: CGFloat = 6
    static let keypadRows: CGFloat = 5
    static let verticalPadding: CGFloat = 6

    static var verticalGaps: CGFloat { keypadRows * keypadSpacing + 2 * verticalPadding }

    static func height(in context: Context) -> CGFloat? {
        // 初回表示から入力欄8行とテンキー5段の高さを確保する
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(context.dynamicTypeSize))
        let rowHeight = max(cellHeight, UIFontMetrics(forTextStyle: .body).scaledValue(for: cellHeight, compatibleWith: traits))
        let keyHeight = UIFontMetrics(forTextStyle: .title1).scaledValue(for: 56, compatibleWith: traits)
        let headerAllowance: CGFloat = 68
        let required = headerAllowance + 8 * rowHeight + 7 * cellSpacing + keypadRows * keyHeight + verticalGaps

        // 高さが足りない端末では上限まで広げ、入力欄をスクロールできるようにする
        return min(required.rounded(.up), context.maxDetentValue)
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
    private enum Field: String, CaseIterable {
        case price = "表示価格"
        case points = "ポイント値引き"
        case reduction = "値引き（金額やポイント）"
        case discount = "％値引き"
        case taxRate = "税率"
        case payment = "実質価格（税込）"
        case contentAmount = "内容量"

        var step: PriceCalculationStep? {
            switch self {
            case .points: .points
            case .reduction: .reduction
            case .discount: .discount
            case .taxRate: .tax
            case .price, .payment, .contentAmount: nil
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

        // 税率と値引率はそれぞれの上限、金額と内容量は共通の上限を使う
        var maximumInput: Decimal {
            switch self {
            case .discount: PriceEntryLimits.maximumDiscount
            case .taxRate: Decimal(PriceEntryLimits.maximumTaxRate)
            default: PriceEntryLimits.maximumInput
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var draft: PriceInput
    @State private var taxRateInput: String
    @State private var content: PriceContent
    @State private var selected: Field
    @State private var replace = true
    @State private var dragID = UUID().uuidString
    @State private var dropTarget: Field?
    @State private var showingHelp = false
    @State private var inputRowsHeight: CGFloat = 0
    private let title: LocalizedStringKey
    let onConfirm: (PriceInput) -> Void

    init(input: PriceInput, calculationVersion: Int, title: LocalizedStringKey, onConfirm: @escaping (PriceInput) -> Void) {
        // 呼び出し元の見出しを使い、キャンセル時は元の入力を残す
        var draft = input
        draft.updateCalculationRules(from: calculationVersion)
        draft.taxOverride = nil
        _draft = State(initialValue: draft)
        _taxRateInput = State(initialValue: input.mode == .direct ? "" : String(input.rate))
        _content = State(initialValue: input.content ?? PriceContent())
        _selected = State(initialValue: input.mode == .direct ? .payment : .price)
        self.title = title
        self.onConfirm = onConfirm
    }

    private var calculationRows: [Field] {
        // ポイント値引きは「値引き（金額やポイント）」にまとめた。値が入った旧記録だけ行を残す
        draft.keypadCalculationOrder.compactMap { step in Field.allCases.first { $0.step == step } }
            .filter { $0 != .points || !value(for: .points).isEmpty }
    }

    private var fields: [Field] {
        [.price] + calculationRows + [.payment, .contentAmount]
    }

    // 「個」の内容量は整数で入力する
    private var acceptsDecimal: Bool { selected == .discount || (selected == .contentAmount && content.unit != .pieces) }

    private var taxRate: Int? {
        guard let rate = yenInput(taxRateInput), rate <= PriceEntryLimits.maximumTaxRate else { return nil }
        return rate
    }

    private var isDirect: Bool { draft.mode == .direct }
    private var canConfirm: Bool {
        !paymentExceedsLimit && rateError == nil && (content.amount.isEmpty || normalizedContent != nil)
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

    private var confirmedContent: PriceContent {
        var value = content
        if value.amount.last == "." { value.amount.removeLast() }
        return value
    }

    private var normalizedContent: PriceContent? {
        let value = confirmedContent
        // 容量の小数は残し、単位が「個」のときだけ整数に制限する
        guard PriceEntryLimits.allowsInput(value.amount, minimum: PriceEntryLimits.minimumContent,
                                          maximum: PriceEntryLimits.maximumInput, decimal: value.unit != .pieces) else { return nil }
        return value
    }

    private var calculationInput: PriceInput {
        var input = draft
        // 数値が空でも単位をドラフトに残し、次回の入力へ引き継ぐ
        input.content = confirmedContent
        if let taxRate { input.rate = taxRate }
        if let index = input.basicAdjustmentIndex(for: .percentage), input.adjustments[index].input.last == "." {
            input.adjustments[index].input.removeLast()
        }
        return input
    }

    private var calculation: Result<PriceResult, Error> {
        Result {
            if let rateError { throw PriceError.message(rateError) }
            return try PriceCalculator.calculate(calculationInput)
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                VStack(spacing: PriceKeypadLayout.keypadSpacing) {
                    scrollableInputRows
                    priceKeypad(maximumKeyHeight: maximumKeyHeight(in: geometry.size.height))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, PriceKeypadLayout.verticalPadding)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 2) {
                        Text("今日の価格")
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .accessibilityAddTraits(.isHeader)
                        Button {
                            showingHelp = true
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了", action: confirm)
                        .fontWeight(.semibold)
                        .disabled(!canConfirm)
                }
            }
        }
        // 背後の画面を透過させず、入力欄と数値を読みやすくする
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        .sheet(isPresented: $showingHelp) {
            // ヘルプを閉じたあとも、入力値と選択中の欄を維持する
            HelpTextSheet(text: """
                **入力手順**
                表示価格の「税抜」か「税込」を選び、値札の金額を入力します。必要な値引きと消費税率を入力してください。「次へ」で表示順に入力欄を切り替え、「完了」で比較画面に反映します。内容量を入力すると、100g・100mL・1個あたりの支払額を確認できます。トイレットペーパーやティッシュは「個」を選び、1パックに入っている数を入力します。

                **計算順**
                値引きや消費税のセルを長押しして上下に移動すると、計算順が変わります。上から順に計算し、消費税のセルで税を加えます。「税込」を選んだ場合も、入力した税率でいったん税抜額に戻してから計算します。

                **店舗とレシートで確認**
                計算順は店舗や値引きの条件によって異なります。値札や値引きの案内を確認し、順番が分からない場合は店舗にお問い合わせください。表示する支払額は目安です。実際の支払額はレジまたはサービス窓口で確認してください。会計後はレシートでもご確認ください。
                """)
        }
    }

    private var scrollableInputRows: some View {
        // 小さい画面ではセルだけをスクロールし、テンキーは下に固定する
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: PriceKeypadLayout.cellSpacing) {
                    priceCell.id(Field.price)
                    ForEach(calculationRows, id: \.self) { field in
                        reorderableRow(field).id(field)
                    }
                    paymentTotal.id(Field.payment)
                    contentInputs.id(Field.contentAmount)
                    paymentNotes
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inputRowsHeight = $0 }
            }
            .onChange(of: selected, initial: true) { _, field in
                scroll.scrollTo(field)
            }
        }
    }

    private func maximumKeyHeight(in sheetHeight: CGFloat) -> CGFloat {
        // 5段分のキーが収まる上限を渡し、余裕があればテンキーの通常の高さを使う
        let room = sheetHeight - PriceKeypadLayout.verticalGaps
        let fitted = ((room - inputRowsHeight) / PriceKeypadLayout.keypadRows).rounded(.down)
        let limitWithOneCell = ((room - PriceKeypadLayout.cellHeight) / PriceKeypadLayout.keypadRows).rounded(.down)
        return min(max(44, fitted), max(32, limitWithOneCell))
    }

    private func priceKeypad(maximumKeyHeight: CGFloat) -> some View {
        NumericKeypad(centerAuxiliary: (title: acceptsDecimal ? "." : "00",
                                       disabled: acceptsDecimal && !replace && value(for: selected).contains(".")),
                      trailingKey: .next(disabled: false),
                      onClear: clearSelectedField,
                      maximumKeyHeight: maximumKeyHeight,
                      keySpacing: PriceKeypadLayout.keypadSpacing,
                      onKey: enter)
    }

    private var priceCell: some View {
        selectorRow(.price, value: displayValue(.price), hasAmount: yenInput(value(for: .price)) != nil) {
            if !isDirect || selected == .price {
                Picker("価格の税区分", selection: Binding(get: { draft.tax }, set: setTaxBasis)) {
                    ForEach(TaxBasis.allCases, id: \.self) { basis in
                        Text(basis.rawValue).tag(basis)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(idealWidth: 108, maxWidth: 145)
            }
        }
    }

    private var taxCell: some View {
        let active = selected == .taxRate
        let rate = displayValue(.taxRate)
        let amount = (try? calculation.get())?.taxAmount
        let taxDisplay = amount.map { yenWithCents($0) } ?? "—"
        return Button {
            select(.taxRate)
        } label: {
            priceInputRow {
                calculationLabel("消費税", symbol: "plus")
                if !isDirect || active {
                    inputValue("税率 \(rate)", active: active)
                }
                inputValue(taxDisplay, active: false, hasAmount: amount != nil)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: PriceKeypadLayout.cellHeight)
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
        _ field: Field, value: String, hasAmount: Bool, unitAtEnd: Bool = false, @ViewBuilder selector: () -> Selector
    ) -> some View {
        let active = selected == field
        let number = inputValue(value, active: active, hasAmount: hasAmount)
            .allowsHitTesting(false).accessibilityHidden(true)
        let control = selector().layoutPriority(1)
        return priceInputRow {
            Text(field.rawValue).allowsHitTesting(false).accessibilityHidden(true)
            if !unitAtEnd { control }
            // 内容量は数値と単位をまとめて右端に揃える
            HStack(spacing: 4) {
                number
                if unitAtEnd { control }
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: PriceKeypadLayout.cellHeight)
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
        // 入力中の行は淡いシステムブルーで示す
        active ? Color(uiColor: .systemBlue).opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground)
    }

    private func fieldButton(_ field: Field) -> some View {
        let active = field == selected
        let canEnter = fields.contains(field)
        let value = displayValue(field)
        let discount = field == .discount ? discountDisplay : nil
        let taxBasis = field.kind.flatMap { draft.basicAdjustmentIndex(for: $0) }.map { draft.adjustments[$0].tax }
        let spokenValue: String
        if let discount {
            spokenValue = "\(value)、値引額 \(discount)"
        } else if let taxBasis, taxBasis == .including, value != "—" {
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
                    inputValue(value, active: active)
                }
                inputValue(discount ?? value, active: discount == nil && active,
                           hasAmount: discount.map { $0 != "—" } ?? (yenInput(self.value(for: field)) != nil))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: PriceKeypadLayout.cellHeight)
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
    private func reorderableRow(_ field: Field) -> some View {
        let row = Group {
            if field == .taxRate { taxCell } else { fieldButton(field) }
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
        return decimalText(value)
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(active ? Color.white : Color.clear, in: Capsule())
    }

    private var paymentTotal: some View {
        let active = selected == .payment
        let total = (try? calculation.get()).map { yen($0.total) }
        let entered = yenInput(value(for: .payment)).map { yen($0) }
        // 直接入力を始めるまでは、選択中も計算済みの支払額を表示する
        let amount = (active ? entered ?? total : total) ?? "—"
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
            .frame(minHeight: PriceKeypadLayout.cellHeight)
            .background(cellBackground(active), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(amount)
        .accessibilityAddTraits(active ? .isSelected : [])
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

    private var contentInputs: some View {
        let basis = content.unit.basis
        let validContent = normalizedContent
        let price = validContent.flatMap { _ in (try? calculation.get())?.price(for: basis) }
        return VStack(spacing: PriceKeypadLayout.cellSpacing) {
            contentField
            // 換算価格は入力前から文字だけで表示する
            priceInputRow {
                Text(basis.label)
                (price.map { yenText($0) } ?? Text(verbatim: "—"))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 10)
            .frame(minHeight: PriceKeypadLayout.cellHeight)
            if !content.amount.isEmpty && validContent == nil {
                Text(content.unit == .pieces ? "個数は1〜999,999の整数で入力してください" : "内容量は1〜999,999で入力してください")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
            }
        }
    }

    private var contentField: some View {
        let amount = value(for: .contentAmount)
        return selectorRow(.contentAmount, value: amount.isEmpty ? "—" : amount, hasAmount: !amount.isEmpty, unitAtEnd: true) {
            Picker("内容量の単位", selection: $content.unit) {
                ForEach(ContentUnit.allCases, id: \.self) { unit in
                    Text(unit.rawValue).tag(unit)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .onChange(of: content.unit) { select(.contentAmount) }
        }
    }

    private var discountDisplay: String {
        guard let index = draft.basicAdjustmentIndex(for: .percentage),
              let result = try? calculation.get(),
              let line = result.lines.first(where: { $0.adjustmentID == draft.adjustments[index].id }) else { return "—" }
        return yenWithCents(-line.amount)
    }

    private func displayValue(_ field: Field) -> String {
        if field == .taxRate { return taxRateInput.isEmpty ? "入力 %" : "\(taxRateInput)%" }
        let value = value(for: field)
        // 入力がないときも、％値引きの欄だと分かるように単位を表示する
        if field == .discount {
            return value.isEmpty ? "ー％" : "\(value)%"
        }
        return yenInput(value).map { yen($0) } ?? "—"
    }

    private func value(for field: Field) -> String {
        if field == .contentAmount { return content.amount }
        if field == .payment { return isDirect ? draft.directPrice : "" }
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
        // 内容量を編集しても、支払額の直接入力モードは維持する
        if selected == .contentAmount {
            content.amount = amount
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
        select(.price)
    }

    private func select(_ field: Field) {
        selected = field
        replace = true
    }

    private func next() {
        let order = fields
        guard let index = order.firstIndex(of: selected) else { return }
        // 内容量まで進んだら先頭に戻る
        select(order[(index + 1) % order.count])
    }

    private func confirm() {
        guard canConfirm else { return }
        onConfirm(calculationInput)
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
        // 上限を超えるキー入力は反映せず、編集中の数値を保つ
        guard PriceEntryLimits.allowsInput(combined, maximum: selected.maximumInput, decimal: acceptsDecimal) else { return }
        replace = false
        update(combined)
    }
}
