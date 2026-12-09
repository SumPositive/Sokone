//
//  商品価格の計算
//  自動計算と直接入力を共通の結果にまとめる
//

import Foundation

private let inputLocale = Locale(identifier: "en_US_POSIX")

func clean(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
}

func searchKey(_ text: String) -> String {
    clean(text).folding(options: [.widthInsensitive, .caseInsensitive], locale: .init(identifier: "ja_JP"))
}

func unsignedDecimal(_ text: String) -> Decimal? {
    let parts = searchKey(text).split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty }),
          parts.joined().count <= 12,
          parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
    return Decimal(string: parts.joined(separator: "."), locale: inputLocale)
}

func yenInput(_ text: String) -> Int? {
    let value = searchKey(text).replacingOccurrences(of: ",", with: "")
    guard (1...9).contains(value.count), value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
    return Int(value)
}

func yen(_ value: Decimal) -> String {
    // 価格の円未満の端数も、小数第2位まで表示する
    let format = Decimal.FormatStyle(locale: .init(identifier: "ja_JP")).precision(.fractionLength(0...2))
    return value.formatted(format) + "円"
}

func yen(_ value: Int) -> String { yen(Decimal(value)) }

func yenWithCents(_ value: Decimal) -> String {
    let format = Decimal.FormatStyle(locale: .init(identifier: "ja_JP")).precision(.fractionLength(2))
    return truncateYen(value, scale: 2).formatted(format) + "円"
}

private func truncateYen(_ value: Decimal, scale: Int) -> Decimal {
    var input = value
    var result = Decimal()
    NSDecimalRound(&result, &input, scale, value < 0 ? .up : .down)
    return result
}

enum EntryMode: String, CaseIterable, Codable {
    case automatic = "自動計算"
    case direct = "税込価格を直接入力"
}

enum TaxBasis: String, CaseIterable, Codable {
    case excluding = "税抜"
    case including = "税込"
}

enum AdjustmentKind: String, CaseIterable, Codable {
    case pointDiscount = "ポイント値引き"
    case percentage = "割引率"
    case fraction = "分数の割引"
    case amount = "値引額"
    case discountAmount = "割引額"
    case earned = "獲得ポイント"
    case redeemed = "ポイント払い"

    var isReduction: Bool { self != .earned && self != .redeemed }
    var isRate: Bool { self == .percentage || self == .fraction }
    var supportsPoints: Bool { self == .pointDiscount || self == .earned || self == .redeemed }

    // 保存済みの種類の値を保ったまま、画面の名称を変える
    var label: String {
        switch self {
        case .amount: "値引き（金額やポイント）"
        case .percentage: "％値引き"
        case .discountAmount: "割引額（円）"
        default: rawValue
        }
    }
}

struct Adjustment: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: AdjustmentKind
    var name = ""
    var input = ""
    var denominator = ""
    var tax: TaxBasis
    var original = false
    var perItem = false
    var usesPoints = false
    var pointValue = "1"
    var isKeypadRow: Bool?

    var title: String { clean(name).isEmpty ? kind.label : clean(name) }

    // 名称や換算条件を持たない値引きだけをテンキーシートに対応させる
    func matchesKeypadKind(_ kind: AdjustmentKind) -> Bool {
        self.kind == kind && name.isEmpty && !perItem && !usesPoints
    }

    init(_ kind: AdjustmentKind, tax: TaxBasis = .including) {
        self.kind = kind
        self.tax = tax
    }

    // 分数を保持し、丸める前に金額と分子を掛ける
    func value() throws -> (numerator: Decimal, denominator: Decimal) {
        guard !clean(input).isEmpty else { return (0, 1) }
        let error = PriceError.message("「\(title)」の値を確認してください")
        switch kind {
        case .percentage:
            guard let rate = unsignedDecimal(input), rate <= 100 else { throw error }
            return (rate, 100)
        case .fraction:
            guard let numerator = yenInput(input), let denominator = yenInput(denominator),
                  0 < denominator, numerator <= denominator else { throw error }
            return (Decimal(numerator), Decimal(denominator))
        default:
            guard let number = yenInput(input) else { throw error }
            if usesPoints && kind.supportsPoints {
                guard let conversion = unsignedDecimal(pointValue), 0 < conversion, conversion <= 1_000 else { throw error }
                return (truncateYen(Decimal(number) * conversion, scale: 0), 1)
            }
            return (Decimal(number), 1)
        }
    }
}

struct StorePricing: Codable {
    // 旧形式の店舗設定を読み込むときだけ使う
    var tax: TaxBasis?
    var adjustments: [Adjustment]
    var calculationVersion: Int?

    var currentAdjustments: [Adjustment] {
        // 旧形式の店舗設定でも、テンキーの基本値引きは税抜小計から始める
        guard let tax else { return adjustments }
        var input = PriceInput()
        input.tax = tax
        input.adjustments = adjustments
        input.updateCalculationRules(from: calculationVersion ?? 1)
        return input.adjustments
    }
}

enum PriceCalculationStep: CaseIterable {
    case points, reduction, discount, tax

    var kind: AdjustmentKind? {
        switch self {
        case .points: .pointDiscount
        case .reduction: .amount
        case .discount: .percentage
        case .tax: nil
        }
    }
}

enum PriceBasis: String, CaseIterable {
    case item = "1点"
    case weight = "100g"
    case volume = "100mL"
    case piece = "1個"

    var label: String { "\(rawValue)あたり" }
}

enum ContentUnit: String, CaseIterable, Codable {
    case grams = "g"
    case kilograms = "kg"
    case milliliters = "mL"
    case liters = "L"
    case pieces = "個"

    var basis: PriceBasis {
        switch self {
        case .grams, .kilograms: .weight
        case .milliliters, .liters: .volume
        case .pieces: .piece
        }
    }
}

struct PriceContent: Codable, Equatable {
    var amount: String
    var unit: ContentUnit

    private enum CodingKeys: String, CodingKey { case amount, unit }

    init(amount: String = "", unit: ContentUnit = .grams) {
        self.amount = amount
        self.unit = unit
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // 旧方式の長さとロール数を外し、価格記録自体は読み込めるようにする
        if try values.decode(String.self, forKey: .unit) == "m" {
            self.init(unit: .pieces)
        } else {
            self.init(amount: try values.decode(String.self, forKey: .amount),
                      unit: try values.decode(ContentUnit.self, forKey: .unit))
        }
    }

    // 1パッケージに含まれる比較単位の数を求める
    var basisCount: Decimal? {
        guard let amount = unsignedDecimal(amount), 0 < amount else { return nil }
        switch unit {
        case .grams, .milliliters: return amount / 100
        case .kilograms, .liters: return amount * 10
        case .pieces: return yenInput(self.amount).map { Decimal($0) }
        }
    }
}

struct PriceInput: Codable, Equatable {
    var mode: EntryMode = .automatic
    var quantity = "1"
    var price = ""
    var bundled = false
    var tax: TaxBasis = .excluding
    var rate = 8
    var taxOverride: Int?
    var adjustments = Self.standardAdjustments()
    var directPrice = ""
    var directAfterPoints = false
    var directRedeemed = ""
    var directEarned = ""
    var content: PriceContent?

    var validContent: PriceContent? {
        guard let content, content.basisCount != nil else { return nil }
        return content
    }

    // 基本の値引きは店頭表示の税区分にかかわらず、消費税を足す前に置く
    static func standardAdjustments() -> [Adjustment] {
        [Adjustment(.pointDiscount, tax: .excluding), Adjustment(.amount, tax: .excluding), Adjustment(.percentage, tax: .excluding)]
    }

    // 基本欄を共有し、名前付きや単品ごとの調整は詳細欄に残す
    func basicAdjustmentIndex(for kind: AdjustmentKind) -> Int? {
        adjustments.firstIndex { $0.isKeypadRow == true && $0.matchesKeypadKind(kind) }
            ?? adjustments.firstIndex { $0.matchesKeypadKind(kind) }
    }

    // 明細の税区分から、テンキーシートでの計算順を組み立てる
    var keypadCalculationOrder: [PriceCalculationStep] {
        let reductions = PriceCalculationStep.allCases.filter { $0.kind != nil }
        let existing = reductions.compactMap { step in
            step.kind.flatMap { basicAdjustmentIndex(for: $0) }.map { (step: step, index: $0) }
        }.sorted { $0.index < $1.index }
        var beforeTax = existing.filter { adjustments[$0.index].tax == .excluding }.map(\.step)
        let afterTax = existing.filter { adjustments[$0.index].tax == .including }.map(\.step)
        // 未登録の金額欄は、税抜段階の％値引きより前に置く
        for step in reductions where !existing.contains(where: { $0.step == step }) {
            let next = step == .discount ? nil : beforeTax.firstIndex(of: .discount)
            beforeTax.insert(step, at: next ?? beforeTax.endIndex)
        }
        return beforeTax + [.tax] + afterTax
    }

    mutating func moveKeypadStep(_ step: PriceCalculationStep, to target: PriceCalculationStep) {
        guard step != target else { return }
        var order = keypadCalculationOrder
        guard let source = order.firstIndex(of: step), let destination = order.firstIndex(of: target) else { return }
        order.remove(at: source)
        order.insert(step, at: destination)
        // 基本欄だけを並べ替え、税セルをまたいだ値引きの税区分を更新する
        let reductionPositions = order.indices.filter { order[$0] != .tax }
        let indices = reductionPositions.compactMap { order[$0].kind }.map { kind in
            if let index = basicAdjustmentIndex(for: kind) { return index }
            adjustments.append(Adjustment(kind, tax: .excluding))
            return adjustments.index(before: adjustments.endIndex)
        }
        var rows = indices.map { index in
            var row = adjustments[index]
            // 同種の明細を追い越しても、テンキーで操作している行を引き継ぐ
            if adjustments.contains(where: { $0.id != row.id && $0.matchesKeypadKind(row.kind) }) {
                row.isKeypadRow = true
            }
            return row
        }
        if let taxPosition = order.firstIndex(of: .tax) {
            for (index, position) in reductionPositions.enumerated() {
                rows[index].tax = position < taxPosition ? .excluding : .including
            }
        }
        for (index, row) in zip(indices.sorted(), rows) {
            adjustments[index] = row
        }
    }

    mutating func updateCalculationRules(from version: Int) {
        // 旧方式の税込入力を編集するときは、基本の値引きを税抜換算後に適用する
        guard version < 3, tax == .including else { return }
        for step in PriceCalculationStep.allCases {
            if let kind = step.kind, let index = basicAdjustmentIndex(for: kind) {
                adjustments[index].tax = .excluding
            }
        }
    }

    func storePricing(version: Int = PriceCalculator.currentVersion) -> StorePricing {
        // 旧方式の記録から店舗設定を作る場合も、現在の明細の税区分に揃える
        var normalized = self
        normalized.updateCalculationRules(from: version)
        return StorePricing(adjustments: normalized.adjustments.map { row in
            var template = row
            template.input = ""
            return template
        }, calculationVersion: PriceCalculator.currentVersion)
    }

    // 保存する方式の入力だけを記録する
    var selectedInput: Self {
        var result = self
        result.content = validContent
        if mode == .automatic {
            result.directPrice = ""
            result.directAfterPoints = false
            result.directRedeemed = ""
            result.directEarned = ""
        } else {
            result.price = ""
            result.adjustments = Self.standardAdjustments()
            result.bundled = false
        }
        if mode == .direct || tax == .including { result.taxOverride = nil }
        return result
    }
}

struct PriceLine: Identifiable, Codable {
    var id = UUID()
    var title: String
    var amount: Decimal
    var basis: Decimal?
    var adjustmentID: UUID?
}

struct PriceResult: Codable {
    var quantity: Int
    var total: Decimal
    var redeemed: Int
    var earned: Int
    var lines: [PriceLine]
    var taxAmount: Decimal?
    var content: PriceContent?

    var contentBasis: PriceBasis? {
        guard let content, content.basisCount != nil else { return nil }
        return content.unit.basis
    }

    var paid: Decimal { total - Decimal(redeemed) }
    var effectiveTotal: Decimal { total - Decimal(earned) }
    // 値引き後に支払う税込額を、記録の比較に使う
    var taxInclusiveUnitPrice: Decimal { total / Decimal(quantity) }

    func price(for basis: PriceBasis) -> Decimal? {
        if basis == .item { return taxInclusiveUnitPrice }
        // 補充用などで複数パッケージを買う場合は、合計内容量で割る
        guard let content, content.unit.basis == basis, let count = content.basisCount else { return nil }
        return total / (count * Decimal(quantity))
    }
}

enum PriceError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}

enum PriceEntryLimits {
    static let maximumInput: Decimal = 999_999
    static let maximumTaxRate = 30
    static let minimumDiscount = Decimal(1) / 10
    static let maximumDiscount = Decimal(999) / 10
    static let minimumContent: Decimal = 1
    static let maximumPayment: Decimal = 1_999_999
    static var paymentLimitMessage: String { "支払額は\(yen(maximumPayment))以下にしてください" }

    static func allowsInput(_ text: String, minimum: Decimal = 0, maximum: Decimal, decimal: Bool) -> Bool {
        // 小数点を押した直後は、小数点の前までの値で上限を判定する
        let value: Decimal?
        if decimal {
            let number = text.last == "." ? String(text.dropLast()) : text
            value = unsignedDecimal(number)
        } else {
            value = yenInput(text).map { Decimal($0) }
        }
        return value.map { minimum <= $0 && $0 <= maximum } ?? false
    }
}

enum PriceCalculator {
    static let currentVersion = 3

    static func calculate(_ input: PriceInput, version: Int = currentVersion) throws -> PriceResult {
        guard let quantity = yenInput(input.quantity), (1...9_999).contains(quantity) else {
            throw PriceError.message("数量は1〜9,999点で入力してください")
        }
        var total: Decimal
        var redeemed: Decimal = 0
        var earned: Decimal = 0
        var lines: [PriceLine] = []
        var taxAmount: Decimal?
        // 既存の記録を編集するときは、保存時の端数処理を使う
        let scale = version < 2 ? 0 : 2

        switch input.mode {
        case .direct:
            guard let entered = yenInput(input.directPrice) else { throw PriceError.message("商品別の税込額を入力してください") }
            if input.directAfterPoints && clean(input.directRedeemed).isEmpty {
                throw PriceError.message("この商品に使ったポイント払いの金額を入力してください")
            }
            redeemed = Decimal(try optionalYen(input.directRedeemed, title: "ポイント払い"))
            earned = Decimal(try optionalYen(input.directEarned, title: "獲得ポイント"))
            total = Decimal(entered) + (input.directAfterPoints ? redeemed : 0)
            lines.append(PriceLine(title: "値引き後の税込額", amount: total))
        case .automatic:
            guard let entered = yenInput(input.price) else { throw PriceError.message("表示価格を円で入力してください") }
            let count = Decimal(quantity)
            let displayed = Decimal(entered) * (input.bundled ? 1 : count)
            let convertsIncludedTax = 3 <= version && input.tax == .including
            let addsTax = input.tax == .excluding || convertsIncludedTax
            if 3 <= version, !(0...100).contains(input.rate) {
                throw PriceError.message("税率は0〜100%の整数で入力してください")
            }
            // 税込の売値は税抜に戻し、換算時の端数は計算中に保持する
            let original = convertsIncludedTax ? displayed * 100 / (100 + Decimal(input.rate)) : displayed
            let active = input.adjustments.filter { !clean($0.input).isEmpty }
            let beforeTax = active.filter { $0.kind.isReduction && $0.tax == .excluding }
            guard addsTax || beforeTax.isEmpty else {
                throw PriceError.message("税抜の値引きを使う場合は売値も税抜で入力してください")
            }
            total = original
            lines.append(PriceLine(title: "表示価格（\(input.tax.rawValue)）", amount: displayed))
            if convertsIncludedTax {
                lines.append(PriceLine(title: "税抜換算額", amount: original))
            }
            if addsTax {
                try apply(beforeTax, original: original, count: count, scale: scale, subtotal: &total, lines: &lines)
                let savedTax = version < 2 ? input.taxOverride : nil
                // 税抜小計が変わらないときは、逆算の端数で店頭の税込額が変わらないようにする
                let keepsDisplayedTotal = convertsIncludedTax && total == original
                let tax = savedTax.map { Decimal($0) } ?? truncateYen(
                    keepsDisplayedTotal ? displayed - original : total * Decimal(input.rate) / 100, scale: scale
                )
                guard 0 <= tax else { throw PriceError.message("消費税額を確認してください") }
                taxAmount = tax
                total = keepsDisplayedTotal ? displayed : total + tax
                lines.append(PriceLine(title: savedTax == nil ? "消費税（\(input.rate)%）" : "消費税（入力額）",
                                       amount: tax))
            }
            let originalWithTax = input.tax == .including ? displayed : original + truncateYen(original * Decimal(input.rate) / 100, scale: scale)
            let afterTax = active.filter { $0.kind.isReduction && $0.tax == .including }
            try apply(afterTax, original: originalWithTax, count: count, scale: scale, subtotal: &total, lines: &lines)
            if convertsIncludedTax { total = truncateYen(total, scale: scale) }
            for row in active where !row.kind.isReduction {
                let value = try row.value().numerator
                if row.kind == .redeemed { redeemed += value } else { earned += value }
            }
        }
        guard redeemed <= total else { throw PriceError.message("ポイント払いは税込支払額以下にしてください") }
        return PriceResult(quantity: quantity, total: total,
                           redeemed: NSDecimalNumber(decimal: redeemed).intValue,
                           earned: NSDecimalNumber(decimal: earned).intValue, lines: lines, taxAmount: taxAmount,
                           content: input.validContent)
    }

    private static func optionalYen(_ text: String, title: String) throws -> Int {
        if clean(text).isEmpty { return 0 }
        guard let value = yenInput(text) else { throw PriceError.message("「\(title)」を円で入力してください") }
        return value
    }

    private static func apply(_ rows: [Adjustment], original: Decimal, count: Decimal, scale: Int,
                              subtotal: inout Decimal, lines: inout [PriceLine]) throws {
        for row in rows {
            let value = try row.value()
            let basis = row.original ? original : subtotal
            let discount: Decimal
            if row.kind.isRate {
                let discountScale = row.kind == .percentage ? scale : 0
                // 単品の金額が不明なときに、平均額から割引を推定しない
                if row.perItem {
                    let unit = truncateYen(basis / count, scale: scale)
                    guard unit * count == basis else {
                        throw PriceError.message("「\(row.title)」の単品価格を特定できません。確定額が分かる場合は直接入力を使ってください")
                    }
                    discount = truncateYen(unit * value.numerator / value.denominator, scale: discountScale) * count
                } else {
                    discount = truncateYen(basis * value.numerator / value.denominator, scale: discountScale)
                }
            } else {
                discount = value.numerator * (row.perItem ? count : 1)
            }
            guard discount <= subtotal else { throw PriceError.message("「\(row.title)」が小計を超えています") }
            subtotal -= discount
            lines.append(PriceLine(title: "\(row.title)（\(row.tax.rawValue)）",
                                   amount: -discount, basis: row.kind.isRate ? basis : nil, adjustmentID: row.id))
        }
    }
}
