// 商品に付いているタグとタグマスターをまとめて編集する

import Combine
import SwiftData
import SwiftUI

func isValidProductTagName(_ name: String) -> Bool {
    (1...16).contains(name.count) && !name.contains(where: \.isNewline)
}

enum ProductTagLimit {
    static let maximum = 30
    static let message = String(localized: "タグは30個まで登録できます")

    static func savedKeys(in context: ModelContext) throws -> Set<String> {
        // 商品のタグは起動時と復元時にタグ一覧へ登録済みのため、タグ一覧だけを数える
        Set(try context.fetch(FetchDescriptor<ProductTag>()).map(\.key).filter { !$0.isEmpty })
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

struct TagAdditionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var name: String
    @State private var savedKeys: Set<String> = []
    @State private var saveError: String?
    @FocusState private var nameFocused: Bool
    private let existingKeys: Set<String>
    private let onSave: (String) -> Void

    init(name: String, existingNames: [String], onSave: @escaping (String) -> Void) {
        _name = State(initialValue: name)
        existingKeys = Set(existingNames.map(searchKey))
        self.onSave = onSave
    }

    private var knownKeys: Set<String> { existingKeys.union(savedKeys) }
    private var hasDuplicateName: Bool { knownKeys.contains(searchKey(name)) }
    private var atLimit: Bool { ProductTagLimit.maximum <= knownKeys.count }
    private var canSave: Bool { isValidProductTagName(clean(name)) && !hasDuplicateName && !atLimit }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        // タグ追加も他の名前欄と同じ色で入力先とエラーを示す
                        OneLineNameField(title: "タグ名", text: $name, isFocused: nameFocused,
                                         hasError: hasDuplicateName || 16 < clean(name).count)
                            .focused($nameFocused)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .onSubmit(save)
                        if hasDuplicateName {
                            Text("既に登録されています").font(.caption).foregroundStyle(.red)
                        } else if 16 < clean(name).count {
                            Text("16文字以内に短くしてください（\(clean(name).count)文字）")
                                .font(.caption).foregroundStyle(.red)
                        }
                    }
                } header: {
                    CatalogHeading("タグ名")
                } footer: {
                    if atLimit { Text(ProductTagLimit.message) }
                }
                if let saveError { Section { Text(saveError).foregroundStyle(.red) } }
            }
            .task {
                // タグの追加シートが開いたら、名前欄ですぐに入力できるようにする
                await Task.yield()
                guard !Task.isCancelled else { return }
                nameFocused = true
            }
            .sokoneListBackground()
            .modifier(EditorNavigation(title: "タグを追加", hasChanges: false, showsCloseButton: true,
                                       canSave: canSave, onCancel: { dismiss() }, onSave: save))
        }
        .opaqueSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func save() {
        // 他の追加画面と同じく、エラー時は完了キーを押しても入力を続けられる
        guard canSave else {
            DispatchQueue.main.async { nameFocused = true }
            return
        }
        do {
            // 追加画面を開いた後に登録されたタグも、確定前に照合する
            savedKeys = try ProductTagLimit.savedKeys(in: context)
            guard canSave else { return }
            onSave(clean(name))
            dismiss()
        } catch {
            saveError = String(localized: "タグの変更を保存できませんでした")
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
            // 見出しの編集操作も指で押しやすくする
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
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
    var isPushed = false
    var onEdit: (ProductTagEdit) -> Void = { _ in }

    private enum Page: Hashable {
        case edit(String)
    }

    @State private var path: [Page] = []
    @State private var showingHelp = false
    @State private var sheetHeight = CatalogSheetHeight()
    @State private var tags: [CatalogTag] = []

    var body: some View {
        Group {
            if isPushed {
                // 設定のナビゲーションを使い、標準の戻るボタンで設定へ戻る
                managementPage
            } else {
                NavigationStack(path: $path) {
                    managementPage
                }
                .presentationDetents([sheetHeight.compactDetent, .large], selection: $sheetHeight.selection)
                .opaqueSheetBackground()
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
                .onChange(of: path) { _, pages in
                    // 詳細にはミドルの高さを確保し、一覧に戻れば実測した高さに戻す
                    if pages.isEmpty {
                        sheetHeight.returnToList()
                    } else if case .edit? = pages.last {
                        sheetHeight.expandForEditing()
                    }
                }
            }
        }
        .onAppear(perform: refreshTags)
        .onChange(of: draftNames) { refreshTags() }
        .onReceive(NotificationCenter.default.publisher(for: CatalogChanges.didSave, object: context).receive(on: RunLoop.main)) { notification in
            if !CatalogChanges.inNotification(notification).intersection([.products, .tags]).isEmpty { refreshTags() }
        }
    }

    private var managementPage: some View {
        ScrollView {
            tagList(tags)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    guard !isPushed else { return }
                    sheetHeight.listHeight = height
                    if path.isEmpty { sheetHeight.fitList() }
                }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if !isPushed, path.isEmpty { sheetHeight.measureListViewport(size) }
        }
        .sokoneCanvasBackground()
        .navigationTitle("タグ編集")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly) }
                }
            }
            ToolbarItem(placement: .principal) {
                // 商品編集と同じアイコンをタイトルの左に置き、右にヘルプを置く
                HStack(spacing: 4) {
                    Label("タグ編集", systemImage: "square.and.pencil")
                        .labelStyle(.titleAndIcon)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    // タイトルのボタンはタグ行の編集と分け、ヘルプを直接開く
                    Button { showingHelp = true } label: {
                        Image(systemName: "questionmark.circle")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("タグ編集のヘルプ")
                }
            }
        }
        .navigationDestination(for: Page.self) { page in
            switch page {
            case .edit(let name):
                TagNameEditor(name: name, productCount: productsUsing(name).count,
                              onSave: { try renameTag(name, to: $0) }, onDelete: { try deleteTag(name) })
            }
        }
        .navigationDestination(isPresented: $showingHelp) {
            helpPage
        }
    }

    private func refreshTags() {
        // 一覧をスクロールしても件数の集計を繰り返さない
        if let catalog = try? context.fetchCatalogTags(including: draftNames) { tags = catalog }
    }

    private func tagList(_ tags: [CatalogTag]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // 店舗一覧と同じように、全行を並べた内容の高さを測る
            VStack(spacing: 0) {
                if tags.isEmpty {
                    Text("タグがありません").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                ForEach(tags) { tag in
                    NavigationLink(value: Page.edit(tag.name)) {
                        // 店舗一覧と同じ商品数表示を使う
                        CatalogManagementLabel(name: tag.name, productCount: tag.productCount)
                    }
                    .buttonStyle(.plain)
                    if tag.id != tags.last?.id { Divider() }
                }
            }
            .padding(.horizontal, 16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            if ProductTagLimit.maximum <= tags.count {
                Text(ProductTagLimit.message).font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func productsUsing(_ tag: String) -> [Product] {
        let key = searchKey(tag)
        return products.filter { $0.tags.contains { searchKey($0) == key } }
    }

    private var helpPage: some View {
        HelpTextPage(title: "タグ編集のヘルプ", text: """
            **タグ名の右の数字**
            そのタグが付いている商品の件数です。アーカイブ済みの商品も含め、件数が多い順に並べています。

            **タグを変更・削除する**
            一覧でタグをタップすると名前の変更や削除ができます。削除すると、商品からもそのタグが外れます。

            **タグを追加する**
            商品編集のタグ欄で「＋」をタップし、タグ名を入力して保存します。商品編集画面でも「保存」をタップすると登録されます。
            """)
    }

    private func renameTag(_ oldName: String, to newName: String) throws {
        let oldKey = searchKey(oldName)
        let newKey = searchKey(newName)
        let master = registeredTags.first { $0.key == oldKey }
        let destination = registeredTags.first { $0.key == newKey }
        let affected = productsUsing(oldName)
        // 既存の名前へまとめる場合は、変更先の表記を使う
        // 既存タグにまとめる場合も、保存する名前の前後の空白・改行は除く
        let resolved = clean(oldKey == newKey ? newName : (tags.first { $0.id == newKey }?.name ?? newName))
        let edit = ProductTagEdit.rename(from: oldName, to: resolved)
        if master != nil || !affected.isEmpty {
            try saveChanges { mutation in
                if oldKey != newKey, destination != nil, let master {
                    context.delete(master)
                } else if let master {
                    mutation.preserve(master, \.key)
                    mutation.preserve(master, \.name)
                    master.key = newKey
                    master.name = resolved
                } else if destination == nil {
                    context.insert(ProductTag(name: resolved))
                }
                for product in affected {
                    mutation.preserve(product, \.tagNames)
                    product.tags = edit.applying(to: product.tags)
                }
            }
        }
        applyToDraft(edit)
    }

    private func deleteTag(_ name: String) throws {
        let master = registeredTags.first { $0.key == searchKey(name) }
        let affected = productsUsing(name)
        let edit = ProductTagEdit.remove(name)
        if master != nil || !affected.isEmpty {
            try saveChanges { mutation in
                if let master { context.delete(master) }
                for product in affected {
                    mutation.preserve(product, \.tagNames)
                    product.tags = edit.applying(to: product.tags)
                }
            }
        }
        applyToDraft(edit)
    }

    private func applyToDraft(_ edit: ProductTagEdit) {
        // 保存前の商品編集にも反映し、後から旧名で保存されるのを防ぐ
        draftNames = edit.applying(to: draftNames)
        onEdit(edit)
    }

    private func saveChanges(_ apply: (inout CatalogMutation) -> Void) throws {
        // 失敗した場合は、このタグ編集で加えた変更だけを取り消し、画面のモデルにも書き戻す
        do { try context.performCatalogMutation(.tags) { apply(&$0) } } catch {
            throw TagManagementError.saveFailed
        }
    }
}

private enum TagManagementError: LocalizedError {
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .saveFailed: "タグの変更を保存できませんでした"
        }
    }
}

private struct TagNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let productCount: Int
    let onSave: (String) throws -> Void
    let onDelete: () throws -> Void
    @FocusState private var nameFocused: Bool
    @State private var input: String
    @State private var confirmingDelete = false
    @State private var errorMessage: String?

    init(name: String, productCount: Int, onSave: @escaping (String) throws -> Void, onDelete: @escaping () throws -> Void) {
        self.name = name
        self.productCount = productCount
        self.onSave = onSave
        self.onDelete = onDelete
        _input = State(initialValue: name)
    }

    private var canSave: Bool {
        isValidProductTagName(clean(input)) && clean(input) != name
    }

    var body: some View {
        Form {
            Section {
                // 同名タグへの変更は従来どおり統合できるようにする
                OneLineNameField(title: "タグ名", text: $input, isFocused: nameFocused,
                                 hasError: 16 < clean(input).count)
                    .focused($nameFocused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit(save)
                if 16 < clean(input).count {
                    Text("16文字以内に短くしてください（\(clean(input).count)文字）")
                        .font(.caption).foregroundStyle(.red)
                }
            } header: {
                CatalogHeading("タグ名")
            } footer: {
                Text("名前を変えると、このタグが付いている商品にも反映されます。同名のタグがあれば1つにまとまります。")
            }
            Section {
                CatalogDeleteButton(title: "このタグを削除") { confirmingDelete = true }
            }
            if let errorMessage { Section { Text(errorMessage).foregroundStyle(.red) } }
        }
        .sokoneListBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("タグ名を変更")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("変更", action: save).disabled(!canSave)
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
        do {
            try onDelete()
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}
