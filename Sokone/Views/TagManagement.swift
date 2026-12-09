// 商品に付いているタグとタグマスターをまとめて編集する

import SwiftData
import SwiftUI

func isValidProductTagName(_ name: String) -> Bool {
    (1...16).contains(name.count) && !name.contains(where: \.isNewline)
}

enum ProductTagLimit {
    static let maximum = 30
    static let message = String(localized: "タグは30個まで登録できます")

    static func savedKeys(in context: ModelContext) throws -> Set<String> {
        // マスター移行前の商品タグも、同じ名前は1個として上限に含める
        let masters = try context.fetch(FetchDescriptor<ProductTag>())
        let products = try context.fetch(FetchDescriptor<Product>())
        return Set((masters.map(\.key) + products.flatMap(\.tags).map(searchKey)).filter { !$0.isEmpty })
    }

    static func allowsAdding(_ names: [String], to existing: Set<String>) -> Bool {
        let added = Set(names.map(searchKey)).subtracting(existing)
        // 既存数が上限を超えていても、新しい名前が増えない保存は許可する
        return added.isEmpty || existing.count + added.count <= maximum
    }
}

enum ProductTagEdit {
    case rename(from: String, to: String)
    case remove(String)

    func applying(to tags: [String]) -> [String] {
        let source: String
        let replacement: String?
        switch self {
        case .rename(let from, let to): (source, replacement) = (from, to)
        case .remove(let name): (source, replacement) = (name, nil)
        }
        let key = searchKey(source)
        guard tags.contains(where: { searchKey($0) == key }) else { return tags }

        // 変更先が同じ商品に付いている場合は、割り当てを1つにまとめる
        var seen = Set<String>()
        return tags.compactMap { name -> String? in
            let nameKey = searchKey(name)
            let updated = nameKey == key || replacement.map(searchKey) == nameKey ? replacement : name
            guard let updated, seen.insert(searchKey(updated)).inserted else { return nil }
            return updated
        }
    }
}

struct TagEditButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "square.and.pencil")
                Text("編集")
            }
            .font(.footnote)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("タグを編集")
    }
}

struct TagManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Product.name) private var products: [Product]
    @Query(sort: \ProductTag.name) private var registeredTags: [ProductTag]
    @Binding var draftNames: [String]
    var onEdit: (ProductTagEdit) -> Void = { _ in }

    private enum Page: Hashable {
        case add
        case edit(String)
    }

    @State private var path: [Page] = []

    private var tags: [String] {
        catalogTags(products, including: registeredTags.map(\.name) + draftNames)
    }

    var body: some View {
        let tags = tags
        let counts = tagCounts
        NavigationStack(path: $path) {
            List {
                if tags.isEmpty {
                    Text("タグがありません").foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(tags, id: \.self) { tag in
                            let count = counts[searchKey(tag), default: 0]
                            NavigationLink(value: Page.edit(tag)) {
                                HStack {
                                    Text(tag)
                                    Spacer()
                                    Text("\(count)")
                                        .monospacedDigit().foregroundStyle(.secondary)
                                        .accessibilityLabel("\(count)件の商品")
                                }
                            }
                        }
                    } header: {
                        Text("タグ名の右に、タグが付いている商品の件数を表示します")
                    } footer: {
                        if ProductTagLimit.maximum <= tags.count { Text(ProductTagLimit.message) }
                    }
                }
            }
            .navigationTitle("タグを編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { path.append(.add) } label: { Label("タグを追加", systemImage: "plus").labelStyle(.iconOnly) }
                        .disabled(ProductTagLimit.maximum <= tags.count)
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .add:
                    TagNameEditor(name: nil, productCount: 0, onSave: addTag)
                case .edit(let name):
                    TagNameEditor(name: name, productCount: productsUsing(name).count,
                                  onSave: { try renameTag(name, to: $0) }, onDelete: { try deleteTag(name) })
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.resizes)
    }

    private var tagCounts: [String: Int] {
        // 表記ゆれを同じタグとして扱い、1商品は各タグにつき1件と数える
        var counts: [String: Int] = [:]
        for product in products {
            for key in Set(product.tags.map(searchKey)) { counts[key, default: 0] += 1 }
        }
        return counts
    }

    private func productsUsing(_ tag: String) -> [Product] {
        let key = searchKey(tag)
        return products.filter { $0.tags.contains { searchKey($0) == key } }
    }

    private func addTag(_ name: String) throws {
        let existing = try ProductTagLimit.savedKeys(in: context).union(draftNames.map(searchKey))
        guard !existing.contains(searchKey(name)) else {
            throw TagManagementError.duplicateName
        }
        guard ProductTagLimit.allowsAdding([name], to: existing) else {
            throw TagManagementError.limitReached
        }
        context.insert(ProductTag(name: name))
        try saveChanges()
    }

    private func renameTag(_ oldName: String, to newName: String) throws {
        let oldKey = searchKey(oldName)
        let newKey = searchKey(newName)
        let master = registeredTags.first { $0.key == oldKey }
        let destination = registeredTags.first { $0.key == newKey }
        let affected = productsUsing(oldName)
        // 既存の名前へまとめる場合は、変更先の表記を使う
        // 既存タグにまとめる場合も、保存する名前の前後の空白・改行は除く
        let resolved = clean(oldKey == newKey ? newName : (tags.first { searchKey($0) == newKey } ?? newName))
        let edit = ProductTagEdit.rename(from: oldName, to: resolved)
        if master != nil || !affected.isEmpty {
            if oldKey != newKey, destination != nil, let master {
                context.delete(master)
            } else if let master {
                master.key = newKey
                master.name = resolved
            } else if destination == nil {
                context.insert(ProductTag(name: resolved))
            }
            for product in affected { product.tags = edit.applying(to: product.tags) }
            try saveChanges()
        }
        applyToDraft(edit)
    }

    private func deleteTag(_ name: String) throws {
        let master = registeredTags.first { $0.key == searchKey(name) }
        let affected = productsUsing(name)
        let edit = ProductTagEdit.remove(name)
        if master != nil || !affected.isEmpty {
            if let master { context.delete(master) }
            for product in affected { product.tags = edit.applying(to: product.tags) }
            try saveChanges()
        }
        applyToDraft(edit)
    }

    private func applyToDraft(_ edit: ProductTagEdit) {
        // 保存前の商品編集にも反映し、後から旧名で保存されるのを防ぐ
        draftNames = edit.applying(to: draftNames)
        onEdit(edit)
    }

    private func saveChanges() throws {
        do { try context.save() } catch {
            context.rollback()
            throw TagManagementError.saveFailed
        }
    }
}

private enum TagManagementError: LocalizedError {
    case duplicateName, limitReached, saveFailed

    var errorDescription: String? {
        switch self {
        case .duplicateName: "同名のタグが登録されています"
        case .limitReached: ProductTagLimit.message
        case .saveFailed: "タグの変更を保存できませんでした"
        }
    }
}

private struct TagNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    let name: String?
    let productCount: Int
    let onSave: (String) throws -> Void
    var onDelete: (() throws -> Void)? = nil
    @State private var input: String
    @State private var confirmingDelete = false
    @State private var errorMessage: String?

    init(name: String?, productCount: Int, onSave: @escaping (String) throws -> Void, onDelete: (() throws -> Void)? = nil) {
        self.name = name
        self.productCount = productCount
        self.onSave = onSave
        self.onDelete = onDelete
        _input = State(initialValue: name ?? "")
    }

    private var canSave: Bool {
        isValidProductTagName(clean(input)) && clean(input) != name
    }

    var body: some View {
        Form {
            Section {
                TextField("タグ名", text: $input)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit(save)
            } footer: {
                Text(name == nil ? "タグ名は1〜16文字で入力してください" : "名前を変えると、このタグが付いている商品にも反映されます。同名のタグがあれば1つにまとまります。")
            }
            if onDelete != nil {
                Section {
                    Button(role: .destructive) {
                        confirmingDelete = true
                    } label: {
                        Label("このタグを削除", systemImage: "trash")
                    }
                }
            }
            if let errorMessage { Section { Text(errorMessage).foregroundStyle(.red) } }
        }
        .navigationTitle(name == nil ? "タグを追加" : "タグ名を変更")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(name == nil ? "追加" : "変更", action: save).disabled(!canSave)
            }
        }
        .alert("このタグを削除しますか？", isPresented: $confirmingDelete) {
            Button("キャンセル", role: .cancel) {}
            Button("削除", role: .destructive, action: delete)
        } message: {
            if 0 < productCount { Text("\(productCount)件の商品からこのタグが外れます") }
        }
    }

    private func save() {
        guard canSave else { return }
        do {
            try onSave(clean(input))
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }

    private func delete() {
        guard let onDelete else { return }
        do {
            try onDelete()
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}
