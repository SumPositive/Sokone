// Open Food FactsにJANコードを照会して商品名を取得する

import Foundation

struct ProductBarcode: Equatable, Sendable {
    let digits: String

    init?(_ input: String) {
        let normalized = input.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        guard [8, 12, 13, 14].contains(normalized.utf8.count),
              normalized.utf8.allSatisfy({ 48 <= $0 && $0 <= 57 }) else { return nil }

        // GS1のチェックデジットで読み間違いを除く
        let total = normalized.utf8.reversed().enumerated().reduce(0) { sum, digit in
            sum + Int(digit.element - 48) * (digit.offset.isMultiple(of: 2) ? 1 : 3)
        }
        guard total.isMultiple(of: 10) else { return nil }
        digits = normalized
    }

    var gtin14: String { String(repeating: "0", count: 14 - digits.count) + digits }
}

struct ProductBarcodeLookup {
    enum LookupError: Error {
        case unavailable, noMatch
    }

    var session: URLSession = .shared

    func lookup(_ code: ProductBarcode) async throws -> String {
        let (data, response) = try await session.data(for: Self.request(for: code))
        try Task.checkCancellation()
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw LookupError.unavailable }
        if status == 404 { throw LookupError.noMatch }
        guard (200..<300).contains(status) else { throw LookupError.unavailable }
        guard let name = try Self.name(in: data, matching: code) else { throw LookupError.noMatch }
        return name
    }

    private static func request(for code: ProductBarcode) throws -> URLRequest {
        // JANコードで照会し、関連データベースも対象にして名称だけを取得する
        var components = URLComponents()
        components.scheme = "https"
        components.host = "world.openfoodfacts.org"
        components.path = "/api/v3/product/\(code.digits)"
        components.queryItems = [
            URLQueryItem(name: "product_type", value: "all"),
            URLQueryItem(name: "fields", value: "code,product_name_ja,product_name")
        ]
        guard let url = components.url else { throw LookupError.unavailable }

        // 提供元が呼び出し元を確認できるようにアプリ名と案内ページを送る
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Sokone/\(version) (https://azukid.com/jp/sumpo/Sokone/sokone.html)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private struct Response: Decodable {
        struct Product: Decodable {
            let code: String
            let japaneseName: String?
            let name: String?

            enum CodingKeys: String, CodingKey {
                case code
                case japaneseName = "product_name_ja"
                case name = "product_name"
            }
        }

        let product: Product?
    }

    static func name(in data: Data, matching code: ProductBarcode) throws -> String? {
        let response = try JSONDecoder().decode(Response.self, from: data)
        // ゼロ埋めの違いを除いてJANコードを照合し、日本語名を優先する
        guard let product = response.product,
              ProductBarcode(product.code)?.gtin14 == code.gtin14 else { return nil }
        for candidate in [product.japaneseName, product.name] {
            let name = candidate?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
            if !name.isEmpty { return name }
        }
        return nil
    }
}
