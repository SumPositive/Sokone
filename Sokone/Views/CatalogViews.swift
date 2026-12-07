//
//  商品と店舗の一覧・編集
//  同名の候補を容量と住所で見分けられるようにする
//

import SwiftData
import SwiftUI

extension Product {
    var choice: CatalogChoice { CatalogChoice(id: id, name: name, detail: packageLabel, archived: archived) }
}

extension Store {
    var choice: CatalogChoice { CatalogChoice(id: id, name: name, detail: address, archived: archived) }
}

struct CatalogHome: View {
    @Query(sort: \Product.name) private var products: [Product]
    @Query(sort: \Store.name) private var stores: [Store]
    @State private var showRecord = false
    @State private var productPath: [UUID] = []
    @State private var editedStore: Store?

    var body: some View {
        TabView {
            NavigationStack(path: $productPath) {
                Form {
                    CatalogPicker(title: "商品", choices: products.map(\.choice), onSelect: { productPath.append($0) }) { request in
                        // 一覧と価格記録で同じ商品編集画面を使う
                        ProductEditor(product: products.first { $0.id == request.choice?.id }, name: request.name) {
                            request.onSave($0.id)
                        }
                    }
                    if products.contains(where: \.archived) {
                        Section("アーカイブ済み") {
                            ForEach(products.filter(\.archived)) { product in
                                NavigationLink(value: product.id) { Text(product.name) }
                            }
                        }
                    }
                }
                .navigationTitle("底値メモ")
                .navigationDestination(for: UUID.self) { id in
                    if let product = products.first(where: { $0.id == id }) {
                        ProductDetail(product: product)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("価格を記録", systemImage: "plus") { showRecord = true }
                    }
                }
                .sheet(isPresented: $showRecord) { PriceEditor() }
            }
            .tabItem { Label("商品", systemImage: "tag") }

            NavigationStack {
                Form {
                    // 追加した店舗は一覧で確認でき、既存のカプセルをタップすると編集に進む
                    CatalogPicker(title: "店舗", choices: stores.map(\.choice), onAdded: { _ in }, onSelect: { id in
                        editedStore = stores.first { $0.id == id }
                    }) { request in
                        StoreEditor(store: stores.first { $0.id == request.choice?.id }, name: request.name) { request.onSave($0.id) }
                    }
                    if stores.contains(where: \.archived) {
                        Section("アーカイブ済み") {
                            ForEach(stores.filter(\.archived)) { store in
                                Button(store.name) { editedStore = store }
                            }
                        }
                    }
                }
                .navigationTitle("店舗")
                .sheet(item: $editedStore) { StoreEditor(store: $0) }
            }
            .tabItem { Label("店舗", systemImage: "storefront") }
        }
    }
}

struct ProductEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    private let product: Product?
    private let onSave: (Product) -> Void
    @State private var name: String
    @State private var capacity: String
    @State private var unit: String
    @State private var listPrice: String
    @State private var target: String
    @State private var archived: Bool
    @State private var error: String?

    init(product: Product? = nil, name: String = "", onSave: @escaping (Product) -> Void = { _ in }) {
        self.product = product
        self.onSave = onSave
        _name = State(initialValue: product?.name ?? name)
        _capacity = State(initialValue: product?.capacity ?? "")
        _unit = State(initialValue: product?.unit ?? "g")
        _listPrice = State(initialValue: product?.listPrice.map { String($0) } ?? "")
        _target = State(initialValue: product?.target.map { String($0) } ?? "")
        _archived = State(initialValue: product?.archived ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("商品情報") {
                    CatalogNameField(title: "商品名", name: $name)
                    NumberField(title: "容量", value: $capacity, unit: capacity.isEmpty ? "" : unit, decimal: true)
                    Dropdown(title: "容量の単位", selection: $unit, options: ["g", "kg", "mL", "L", "個", "枚", "袋", "本", "組"]) { $0 }
                    NumberField(title: "定価（税抜）", value: $listPrice)
                }
                Section {
                    NumberField(title: "買う目安", value: $target)
                    if !target.isEmpty {
                        Button("買う目安を解除", role: .destructive) { target = "" }
                    }
                } footer: {
                    Text("1点あたりの実質価格が設定額以下なら「買いどき」と表示します")
                }
                if product != nil {
                    Section { Toggle("アーカイブ", isOn: $archived) }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(product == nil ? "商品を追加" : "商品を編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(!(1...16).contains(clean(name).count))
                }
            }
        }
    }

    private func save() {
        if !capacity.isEmpty && (unsignedDecimal(capacity) ?? 0) <= 0 {
            error = "容量は0より大きい値を入力してください"
            return
        }
        let item = product ?? Product(name: clean(name))
        item.name = clean(name)
        item.capacity = capacity
        item.unit = unit
        item.listPrice = yenInput(listPrice)
        item.target = yenInput(target)
        item.archived = archived
        if product == nil { context.insert(item) }
        do {
            try context.save()
            onSave(item)
            dismiss()
        } catch {
            context.rollback()
            self.error = "商品を保存できませんでした"
        }
    }
}

struct StoreEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    private let store: Store?
    private let onSave: (Store) -> Void
    @State private var name: String
    @State private var address: String
    @State private var phone: String
    @State private var archived: Bool
    @State private var clearTemplate = false
    @State private var error: String?

    init(store: Store? = nil, name: String = "", onSave: @escaping (Store) -> Void = { _ in }) {
        self.store = store
        self.onSave = onSave
        _name = State(initialValue: store?.name ?? name)
        _address = State(initialValue: store?.address ?? "")
        _phone = State(initialValue: store?.phone ?? "")
        _archived = State(initialValue: store?.archived ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("店舗情報") {
                    CatalogNameField(title: "店舗名", name: $name)
                    TextField("住所", text: $address).textContentType(.fullStreetAddress)
                    TextField("電話番号", text: $phone).keyboardType(.phonePad).textContentType(.telephoneNumber)
                }
                if store != nil {
                    Section {
                        Toggle("アーカイブ", isOn: $archived)
                        if store?.pricingData != nil {
                            Toggle("保存した価格入力欄を解除", isOn: $clearTemplate)
                        }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(store == nil ? "店舗を追加" : "店舗を編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(!(1...16).contains(clean(name).count))
                }
            }
        }
    }

    private func save() {
        let item = store ?? Store(name: clean(name))
        item.name = clean(name)
        item.address = clean(address)
        item.phone = clean(phone)
        item.archived = archived
        if clearTemplate { item.pricingData = nil }
        if store == nil { context.insert(item) }
        do {
            try context.save()
            onSave(item)
            dismiss()
        } catch {
            context.rollback()
            self.error = "店舗を保存できませんでした"
        }
    }
}

private struct CatalogNameField: View {
    let title: String
    @Binding var name: String

    var body: some View {
        let count = clean(name).count
        TextField(title, text: $name)
        Text(16 < count ? "16文字以内に短くしてください（\(count)文字）" : "\(count) / 16文字")
            .font(.caption)
            .foregroundStyle(16 < count ? Color.red : Color.secondary)
    }
}
