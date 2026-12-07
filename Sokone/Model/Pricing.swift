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
    let format = Decimal.FormatStyle(locale: .init(identifier: "ja_JP")).precision(.fractionLength(0...2))
    let text = value.formatted(format)
    var input = value
    var rounded = Decimal()
    NSDecimalRound(&rounded, &input, 2, .plain)
    return (rounded == value ? "" : "約") + text + "円"
}

func yen(_ value: Int) -> String { yen(Decimal(value)) }

func floorYen(_ value: Decimal) -> Decimal {
    var input = value
    var result = Decimal()
    NSDecimalRound(&result, &input, 0, .down)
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
    case earned = "獲得ポイント"
    case redeemed = "ポイント払い"

    var isReduction: Bool { self != .earned && self != .redeemed }
    var isRate: Bool { self == .percentage || self == .fraction }
    var supportsPoints: Bool { self == .pointDiscount || self == .earned || self == .redeemed }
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

    var title: String { clean(name).isEmpty ? kind.rawValue : clean(name) }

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
                return (floorYen(Decimal(number) * conversion), 1)
            }
            return (Decimal(number), 1)
        }
    }
}

struct StorePricing: Codable {
    var tax: TaxBasis
    var rate: Int
    var adjustments: [Adjustment]
}

struct PriceInput: Codable, Equatable {
    var mode: EntryMode = .automatic
    var quantity = "1"
    var price = ""
    var bundled = false
    var tax: TaxBasis = .excluding
    var rate = 8
    var adjustments = Self.standard(for: .excluding)
    var directPrice = ""
    var directAfterPoints = false
    var directRedeemed = ""
    var directEarned = ""

    static func standard(for tax: TaxBasis) -> [Adjustment] {
        [Adjustment(.percentage, tax: tax), Adjustment(.amount, tax: tax), Adjustment(.pointDiscount)]
    }

    var storePricing: StorePricing {
        StorePricing(tax: tax, rate: rate, adjustments: adjustments.map { row in
            var template = row
            template.input = ""
            return template
        })
    }

    // 保存する方式の入力だけを記録する
    var selectedInput: Self {
        var result = self
        if mode == .automatic {
            result.directPrice = ""
            result.directAfterPoints = false
            result.directRedeemed = ""
            result.directEarned = ""
        } else {
            result.price = ""
            result.adjustments = Self.standard(for: .excluding)
            result.bundled = false
        }
        return result
    }
}

struct PriceLine: Identifiable, Codable {
    var id = UUID()
    var title: String
    var amount: Int
    var basis: Int?
}

struct PriceResult: Codable {
    var quantity: Int
    var total: Int
    var redeemed: Int
    var earned: Int
    var lines: [PriceLine]

    var paid: Int { total - redeemed }
    var effectiveTotal: Int { total - earned }
    var unitPrice: Decimal { Decimal(effectiveTotal) / Decimal(quantity) }
}

enum PriceError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}

enum PriceCalculator {
    static func calculate(_ input: PriceInput) throws -> PriceResult {
        guard let quantity = yenInput(input.quantity), (1...9_999).contains(quantity) else {
            throw PriceError.message("数量は1〜9,999点で入力してください")
        }
        var total: Decimal
        var redeemed: Decimal = 0
        var earned: Decimal = 0
        var lines: [PriceLine] = []

        switch input.mode {
        case .direct:
            guard let entered = yenInput(input.directPrice) else { throw PriceError.message("商品別の税込額を入力してください") }
            if input.directAfterPoints && clean(input.directRedeemed).isEmpty {
                throw PriceError.message("この商品に使ったポイント払いの金額を入力してください")
            }
            redeemed = Decimal(try optionalYen(input.directRedeemed, title: "ポイント払い"))
            earned = Decimal(try optionalYen(input.directEarned, title: "獲得ポイント"))
            total = Decimal(entered) + (input.directAfterPoints ? redeemed : 0)
            lines.append(PriceLine(title: "値引き後の税込額", amount: NSDecimalNumber(decimal: total).intValue))
        case .automatic:
            guard let entered = yenInput(input.price) else { throw PriceError.message("売値を円で入力してください") }
            let count = Decimal(quantity)
            let original = Decimal(entered) * (input.bundled ? 1 : count)
            let active = input.adjustments.filter { !clean($0.input).isEmpty }
            let beforeTax = active.filter { $0.kind.isReduction && $0.tax == .excluding }
            guard input.tax == .excluding || beforeTax.isEmpty else {
                throw PriceError.message("税抜の値引きを使う場合は売値も税抜で入力してください")
            }
            total = original
            lines.append(PriceLine(title: "売値（\(input.tax.rawValue)）", amount: NSDecimalNumber(decimal: original).intValue))
            if input.tax == .excluding {
                try apply(beforeTax, original: original, count: count, subtotal: &total, lines: &lines)
                let tax = floorYen(total * Decimal(input.rate) / 100)
                total += tax
                lines.append(PriceLine(title: "消費税（\(input.rate)%）", amount: NSDecimalNumber(decimal: tax).intValue))
            }
            let originalWithTax = input.tax == .including ? original : original + floorYen(original * Decimal(input.rate) / 100)
            let afterTax = active.filter { $0.kind.isReduction && $0.tax == .including }
            try apply(afterTax, original: originalWithTax, count: count, subtotal: &total, lines: &lines)
            for row in active where !row.kind.isReduction {
                let value = try row.value().numerator
                if row.kind == .redeemed { redeemed += value } else { earned += value }
            }
        }
        guard redeemed <= total else { throw PriceError.message("ポイント払いは税込支払額以下にしてください") }
        return PriceResult(quantity: quantity, total: NSDecimalNumber(decimal: total).intValue,
                           redeemed: NSDecimalNumber(decimal: redeemed).intValue,
                           earned: NSDecimalNumber(decimal: earned).intValue, lines: lines)
    }

    private static func optionalYen(_ text: String, title: String) throws -> Int {
        if clean(text).isEmpty { return 0 }
        guard let value = yenInput(text) else { throw PriceError.message("「\(title)」を円で入力してください") }
        return value
    }

    private static func apply(_ rows: [Adjustment], original: Decimal, count: Decimal,
                              subtotal: inout Decimal, lines: inout [PriceLine]) throws {
        for row in rows {
            let value = try row.value()
            let basis = row.original ? original : subtotal
            let discount: Decimal
            if row.kind.isRate {
                // 単品の金額が不明なときに、平均額から割引を推定しない
                if row.perItem {
                    let unit = floorYen(basis / count)
                    guard unit * count == basis else {
                        throw PriceError.message("「\(row.title)」の単品価格を特定できません。確定額が分かる場合は直接入力を使ってください")
                    }
                    discount = floorYen(unit * value.numerator / value.denominator) * count
                } else {
                    discount = floorYen(basis * value.numerator / value.denominator)
                }
            } else {
                discount = value.numerator * (row.perItem ? count : 1)
            }
            guard discount <= subtotal else { throw PriceError.message("「\(row.title)」が小計を超えています") }
            subtotal -= discount
            lines.append(PriceLine(title: "\(row.title)（\(row.tax.rawValue)）",
                                   amount: -NSDecimalNumber(decimal: discount).intValue,
                                   basis: row.kind.isRate ? NSDecimalNumber(decimal: basis).intValue : nil))
        }
    }
}
