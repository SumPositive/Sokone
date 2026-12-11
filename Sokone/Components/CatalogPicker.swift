//
//  商品・店舗のカプセル選択
//  Packlin のタグ欄と同じ配置で検索、追加、編集を扱う
//

import SwiftUI

struct CatalogChoice: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let archived: Bool

    func label(in choices: [Self]) -> String {
        let shared = choices.contains { $0.id != id && searchKey($0.name) == searchKey(name) }
        return shared && !detail.isEmpty ? "\(name) \(detail)" : name
    }
}

struct CatalogEditRequest: Identifiable {
    let id = UUID()
    var choice: CatalogChoice?
    var name = ""
    var onSave: (UUID) -> Void = { _ in }
}

struct CatalogPicker<Editor: View>: View {
    private enum Destination: Identifiable {
        case add(String)
        case manage
        case help

        var id: Int {
            switch self {
            case .add: 0
            case .manage: 1
            case .help: 2
            }
        }
    }

    let title: String
    let choices: [CatalogChoice]
    private let fixedChoice: CatalogChoice?
    var selected: UUID?
    private let selectionNote: LocalizedStringKey?
    private let helpText: LocalizedStringKey?
    let onSelect: (UUID) -> Void
    /// 名前だけで登録して ID を返す。失敗時は nil（追加画面で入力し直す）
    let onCreate: (String) -> UUID?
    let editor: (CatalogEditRequest) -> Editor

    @FocusState private var searchFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var capsuleHeight: CGFloat = 32
    @State private var search = ""
    @State private var destination: Destination?
    @State private var addedID: UUID?
    private let addIconName = "plus.circle.fill"

    init(title: String, choices: [CatalogChoice], fixedChoice: CatalogChoice? = nil,
         selected: UUID? = nil, selectionNote: LocalizedStringKey? = nil,
         helpText: LocalizedStringKey? = nil,
         onSelect: @escaping (UUID) -> Void,
         onCreate: @escaping (String) -> UUID?,
         @ViewBuilder editor: @escaping (CatalogEditRequest) -> Editor) {
        self.title = title
        self.choices = choices
        self.fixedChoice = fixedChoice
        self.selected = selected
        self.selectionNote = selectionNote
        self.helpText = helpText
        self.onSelect = onSelect
        self.onCreate = onCreate
        self.editor = editor
    }

    private var available: [CatalogChoice] {
        // 固定候補は選択リストの先頭に置き、編集一覧は登録済みの候補だけにする
        (fixedChoice.map { [$0] } ?? []) + choices.filter { !$0.archived || $0.id == selected }
    }
    private var keyword: String { searchKey(search) }
    private var canAdd: Bool { !keyword.isEmpty && !available.contains { searchKey($0.name) == keyword } }
    var body: some View {
        let available = available
        let visible = available.filter { choice in
            keyword.isEmpty || searchKey(choice.name).contains(keyword) || searchKey(choice.detail).contains(keyword)
        }
        CatalogSheet(title: LocalizedStringKey(title), isInputFocused: searchFocused) {
            // 検索と候補をシートの地に直接配置し、間に区切り線を入れる
            VStack(alignment: .leading, spacing: 10) {
                searchBar
                Divider()
                candidateContent(visible, in: available)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        } actions: {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 4) {
                    Text(LocalizedStringKey(title))
                        .font(.headline)
                        .oneLineName()
                        .accessibilityAddTraits(.isHeader)
                    Button {
                        searchFocused = false
                        destination = .help
                    } label: {
                        Image(systemName: "questionmark.circle")
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title)の選び方")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    searchFocused = false
                    destination = .manage
                } label: {
                    Label("編集", systemImage: "square.and.pencil").labelStyle(.titleAndIcon)
                }
                .accessibilityLabel("\(title)を編集")
            }
        }
        .sheet(item: $destination, onDismiss: finishAdding) { screen in
            switch screen {
            case .add(let name):
                editor(CatalogEditRequest(name: name, onSave: { addedID = $0 }))
            case .manage:
                CatalogManagement(title: title, choices: choices, editor: editor)
            case .help:
                // 店舗などに固有の説明があれば、その内容を表示する
                HelpTextSheet(text: helpText ?? "検索欄に入力すると候補が絞られます\n\n一致する名前がなければ「追加」を押してください\n\n登録済みの情報は「編集」から変更できます")
            }
        }
    }

    private var searchBar: some View {
        // 商品・タグと同じ検索欄を使い、Enterによる既存候補の選択は引き継ぐ
        CatalogSearchBar(text: $search, focused: $searchFocused, searchLabel: "\(title)を探して無ければ追加",
                         addLabel: "\(title)を追加", canAdd: canAdd, onSubmit: submit, onAdd: add)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }

    private func candidateContent(_ visible: [CatalogChoice], in available: [CatalogChoice]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            candidates(visible, in: available)
            // 初期選択の理由は候補の下に表示する
            if let selectionNote {
                Label(selectionNote, systemImage: "location")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func candidates(_ visible: [CatalogChoice], in available: [CatalogChoice]) -> some View {
        Group {
            if visible.isEmpty {
                // 追加ボタンと同じアイコンを案内文に埋め込む
                if canAdd {
                    let addIcon = Text(Image(systemName: addIconName)).foregroundColor(.accentColor)
                    Text("\(addIcon)をタップすれば追加できます")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .accessibilityLabel("追加ボタンをタップすれば追加できます")
                } else {
                    Text("名前を入力すると\(title)を追加できます")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                // 候補を空き幅に繰り上げず、折り返し後も利用件数順を保つ
                AZFlowLayout(spacing: CompactCatalogSpacing.horizontal, rowSpacing: CompactCatalogSpacing.vertical,
                             alignment: .leading) {
                    ForEach(visible) { choice in
                        CatalogCapsule(title: choice.label(in: available), selected: choice.id == selected,
                                       minHeight: CompactCatalogSpacing.minimumHeight) {
                            searchFocused = false
                            onSelect(choice.id)
                        }
                    }
                }
            }
        }
        // 絞り込みで候補が減っても、入力中は2行分の高さを確保する
        .frame(maxWidth: .infinity,
               minHeight: searchFocused ? 2 * max(CompactCatalogSpacing.minimumHeight, capsuleHeight) + CompactCatalogSpacing.vertical : nil,
               alignment: .topLeading)
    }

    // 改行キーでは同名または候補1件の既存項目だけを選ぶ
    private func submit() {
        searchFocused = false
        guard !keyword.isEmpty else { return }
        let available = available
        let visible = available.filter { searchKey($0.name).contains(keyword) || searchKey($0.detail).contains(keyword) }
        if let choice = available.first(where: { searchKey($0.name) == keyword }) ?? (visible.count == 1 ? visible.first : nil) {
            onSelect(choice.id)
        }
    }

    /// 詳細は入力せず名前だけで即保存して選ぶ。16字を超えるなど保存できないときは追加画面を開く
    private func add() {
        searchFocused = false
        let name = clean(search)
        if (1...16).contains(name.count), let id = onCreate(name) {
            search = ""
            onSelect(id)
        } else {
            destination = .add(name)
        }
    }

    private func finishAdding() {
        guard let addedID else { return }
        self.addedID = nil
        search = ""
        onSelect(addedID)
    }
}

// 主画面と編集画面のタグ、記録フォームの店舗に使う間隔
enum CompactCatalogSpacing {
    static let horizontal: CGFloat = 4
    static let vertical: CGFloat = 0
    static let minimumHeight: CGFloat = 40
}

// 商品・店舗の選択と商品タグの選択で同じカプセルを使う
struct CatalogCapsule: View {
    enum Style {
        case standard, lemon
    }

    let title: String
    let selected: Bool
    var muted = false
    var minHeight: CGFloat = 44
    var style: Style = .standard
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var lavender: Color {
        colorScheme == .dark ? Color(red: 0.72, green: 0.62, blue: 1) : Color(red: 0.56, green: 0.46, blue: 0.86)
    }

    private var lemonFill: Color {
        colorScheme == .dark ? Color(red: 0.39, green: 0.29, blue: 0.10) : Color(red: 1, green: 0.85, blue: 0.41)
    }

    var body: some View {
        // 一覧の特殊な絞り込みは薄字にし、選択中は背景と枠で示す
        let foreground: Color = if style == .lemon && selected { .primary }
            else if muted { .secondary }
            else if selected { colorScheme == .dark ? .black : .white }
            else { .primary }
        let fill: Color = if !selected { Color(uiColor: .systemBackground) }
            else if style == .lemon { lemonFill }
            else if muted { Color(uiColor: .tertiarySystemFill) }
            else { lavender }
        // 主画面のタグはレモン色になじむ枠を使う
        let border: Color = if style == .lemon { Color(red: 0.69, green: 0.49, blue: 0.13) }
            else { muted ? .secondary : lavender }
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .oneLineName()
                .foregroundStyle(foreground)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(fill, in: Capsule())
                .overlay { Capsule().strokeBorder(border.opacity(selected ? 0.85 : 0.42), lineWidth: selected ? 1.5 : 1) }
                // 文字の幅は変えず、描画の外側までタップできるようにする
                .frame(minHeight: minHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// 店舗の選択と編集で、内容の高さに合わせたシートを共通化する
struct CatalogSheet<Content: View, Actions: ToolbarContent>: View {
    let title: LocalizedStringKey
    var isInputFocused = false
    var background = Color(uiColor: .systemBackground)
    var showsCancel = false
    @ViewBuilder let content: () -> Content
    @ToolbarContentBuilder let actions: () -> Actions
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 0
    @State private var mediumViewport: CGSize = .zero
    @State private var fittedDetent: PresentationDetent = .medium
    @State private var selectedDetent: PresentationDetent = .medium

    var body: some View {
        NavigationStack {
            ScrollView {
                content()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        contentHeight = height
                        updateFittedDetent()
                    }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                measureMediumViewport(size)
            }
            .onChange(of: isInputFocused) { _, focused in
                if !focused { updateFittedDetent() }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if showsCancel {
                        Button("キャンセル") { dismiss() }
                    } else {
                        Button { dismiss() } label: {
                            Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
                        }
                    }
                }
                actions()
            }
        }
        .presentationBackground(background)
        .presentationDetents([fittedDetent, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }

    private func measureMediumViewport(_ size: CGSize) {
        guard !isInputFocused, selectedDetent != .large, 0 < size.height else { return }
        // 画面幅が変わったら、ミドルの表示領域を測り直す
        if mediumViewport.width != size.width, selectedDetent != .medium {
            mediumViewport = .zero
            fittedDetent = .medium
            selectedDetent = .medium
            return
        }
        guard selectedDetent == .medium else { return }
        if mediumViewport.width != size.width || mediumViewport.height < size.height {
            mediumViewport = size
        }
        updateFittedDetent()
    }

    private func updateFittedDetent() {
        guard !isInputFocused, 0 < contentHeight, 0 < mediumViewport.height else { return }
        // ミドル未満に収まるときだけ、タイトル行を含む高さまで縮める
        let titleAllowance: CGFloat = 60
        let minimumReduction: CGFloat = 12
        let compactDetent: PresentationDetent = contentHeight + minimumReduction < mediumViewport.height
            ? .height((contentHeight + titleAllowance).rounded(.up)) : .medium
        fittedDetent = compactDetent
        // ハンドルで最大まで広げた場合は、一覧が変わっても高さを保つ
        if selectedDetent != .large { selectedDetent = compactDetent }
    }
}

private struct CatalogManagement<Editor: View>: View {
    let title: String
    let choices: [CatalogChoice]
    let editor: (CatalogEditRequest) -> Editor
    @State private var request: CatalogEditRequest?

    var body: some View {
        CatalogSheet(title: "店舗編集", background: Color(uiColor: .systemGroupedBackground)) {
            // 行の実際の高さを測れるよう、編集一覧もスクロール内にまとめる
            VStack(spacing: 0) {
                if choices.isEmpty {
                    Text("登録済みの\(title)がありません").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                }
                ForEach(choices) { choice in
                    Button {
                        request = CatalogEditRequest(choice: choice)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(choice.name).foregroundStyle(.primary).oneLineName()
                                if !choice.detail.isEmpty { Text(choice.detail).font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if choice.archived { Image(systemName: "archivebox").accessibilityLabel("アーカイブ（非表示）") }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if choice.id != choices.last?.id { Divider() }
                }
            }
            .padding(.horizontal, 16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        } actions: {
            ToolbarItem(placement: .principal) {
                Text("店舗編集").font(.headline).accessibilityAddTraits(.isHeader)
            }
        }
        .sheet(item: $request) { editor($0) }
    }
}
