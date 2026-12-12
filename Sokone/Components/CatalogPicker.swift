//
//  商品・店舗のカプセル選択
//  Packlin のタグ欄と同じ配置で検索、追加、編集を扱う
//

import SwiftUI

// Packlin と同じ表記ゆれを吸収して、候補の部分一致に使う
struct CatalogSearchQuery {
    private static let voicedMarks: Set<Unicode.Scalar> = ["\u{3099}", "\u{309A}"]
    private let key: String

    init(_ text: String) { key = Self.normalized(clean(text)) }

    func matches(_ text: String) -> Bool {
        key.isEmpty || Self.normalized(text).contains(key)
    }

    private static func normalized(_ text: String) -> String {
        let width = text.folding(options: .widthInsensitive, locale: nil)
        let kana = width.applyingTransform(.hiraganaToKatakana, reverse: false) ?? width
        let folded = kana.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        // 結合用の濁点・半濁点を外し、残った文字を合成し直す
        let scalars = folded.decomposedStringWithCanonicalMapping.unicodeScalars.filter { !voicedMarks.contains($0) }
        return String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
    }
}

struct CatalogChoice: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let archived: Bool
    var productCount = 0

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
    private enum Destination: Hashable {
        case add(String)
        case manage
        case archive
        case edit(UUID)
        case help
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

    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var capsuleHeight: CGFloat = 32
    @State private var search = ""
    @State private var path: [Destination] = []
    @State private var sheetHeight = CatalogSheetHeight()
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
        // 受け取った商品件数順を保ち、固定候補だけ先頭に置く
        (fixedChoice.map { [$0] } ?? []) + choices.filter { !$0.archived || $0.id == selected }
    }
    private var keyword: String { searchKey(search) }
    private var canAdd: Bool { !keyword.isEmpty && !available.contains { searchKey($0.name) == keyword } }

    var body: some View {
        NavigationStack(path: $path) {
            pickerPage
                .navigationDestination(for: Destination.self, destination: destinationPage)
        }
        .opaqueSheetBackground(.systemBackground)
        .presentationDetents([sheetHeight.compactDetent, .large], selection: $sheetHeight.selection)
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .onChange(of: path.isEmpty) { _, atRoot in
            guard atRoot else { return }
            sheetHeight.returnToList(refit: !searchFocused)
        }
    }

    private var pickerPage: some View {
        let available = available
        let visible = matchingChoices(in: available)
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                searchBar
                Divider()
                candidateContent(visible, in: available)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                sheetHeight.listHeight = height
                if path.isEmpty, !searchFocused { sheetHeight.fitList() }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if path.isEmpty, !searchFocused { sheetHeight.measureListViewport(size) }
        }
        .onChange(of: searchFocused) { _, focused in
            if path.isEmpty, !focused { sheetHeight.fitList() }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(LocalizedStringKey(title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 下矢印は店舗選択だけに置き、遷移先では標準の戻る操作を使う
            ToolbarItem(placement: .topBarLeading) {
                Button { dismiss() } label: {
                    Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
                }
            }
            ToolbarItem(placement: .principal) {
                HStack(spacing: 4) {
                    Text(LocalizedStringKey(title)).font(.headline).oneLineName()
                        .accessibilityAddTraits(.isHeader)
                    Button { open(.help) } label: {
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
                Button { open(.manage) } label: {
                    Label("編集", systemImage: "square.and.pencil").labelStyle(.titleAndIcon)
                }
                .accessibilityLabel("\(title)を編集")
            }
        }
    }

    private func matchingChoices(in choices: [CatalogChoice]) -> [CatalogChoice] {
        // 店舗名と住所の両方を検索し、候補表示と確定キーで同じ結果を使う
        let query = CatalogSearchQuery(search)
        return choices.filter { query.matches($0.name) || query.matches($0.detail) }
    }

    @ViewBuilder
    private func destinationPage(_ destination: Destination) -> some View {
        switch destination {
        case .manage, .archive:
            let archived = destination == .archive
            destinationScroll(destination, title: archived ? "アーカイブ" : "店舗編集", showsEditIcon: !archived) {
                managementList(archived: archived)
            }
        case .edit(let id):
            destinationScroll(destination, title: "店舗編集", showsEditIcon: true) {
                if let choice = choices.first(where: { $0.id == id }) {
                    editor(CatalogEditRequest(choice: choice))
                } else {
                    Text("店舗が見つかりません").foregroundStyle(.secondary)
                }
            }
        case .add(let name):
            destinationScroll(destination, title: "店舗を追加") {
                editor(CatalogEditRequest(name: name, onSave: onSelect))
            }
        case .help:
            destinationScroll(destination, title: "店舗の選び方") {
                Text(helpText ?? "検索欄に入力すると候補が絞られます\n\n一致する名前がなければ「追加」を押してください\n\n登録済みの情報は「編集」から変更できます")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
        }
    }

    private func destinationScroll<Content: View>(_ destination: Destination, title: LocalizedStringKey,
                                                   showsEditIcon: Bool = false,
                                                   @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if destination != .help, path.last == destination {
                        sheetHeight.expandForEditing(ifNeededFor: height)
                    }
                }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsEditIcon {
                // 店舗編集の見出しにタグ編集と同じアイコンを添える
                ToolbarItem(placement: .principal) {
                    Label(title, systemImage: "square.and.pencil")
                        .labelStyle(.titleAndIcon)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
    }

    private func open(_ destination: Destination) {
        searchFocused = false
        path.append(destination)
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
        let visible = matchingChoices(in: available)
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
            open(.add(name))
        }
    }

    private func managementList(archived: Bool) -> some View {
        let visibleChoices = choices.filter { $0.archived == archived }
        let emptyTitle: LocalizedStringKey = archived ? "アーカイブ済みの店舗がありません" : "表示中の\(title)がありません"
        return VStack(spacing: 0) {
            if visibleChoices.isEmpty {
                Text(emptyTitle)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            }
            ForEach(visibleChoices) { choice in
                Button {
                    open(.edit(choice.id))
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(choice.name).foregroundStyle(.primary).oneLineName()
                            if !choice.detail.isEmpty { Text(choice.detail).font(.footnote).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Text("\(choice.productCount)")
                            .monospacedDigit().foregroundStyle(.secondary)
                            .accessibilityLabel("\(choice.productCount)件の商品")
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if choice.id != visibleChoices.last?.id { Divider() }
            }
            if !archived {
                Divider()
                Button {
                    open(.archive)
                } label: {
                    HStack {
                        Label("アーカイブ", systemImage: "archivebox")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

// 店舗とタグの一覧を実測し、ミドルを上限にシートの高さを揃える
struct CatalogSheetHeight {
    var listHeight: CGFloat = 0
    var selection: PresentationDetent = .medium
    private var mediumViewport: CGSize = .zero
    private var fittedHeight: CGFloat?
    private var expandedForEditing = false
    private let titleAllowance: CGFloat = 60

    private var fittedDetent: PresentationDetent { fittedHeight.map { .height($0) } ?? .medium }
    var compactDetent: PresentationDetent { expandedForEditing ? .medium : fittedDetent }

    mutating func measureListViewport(_ size: CGSize) {
        guard selection != .large, 0 < size.height else { return }
        // 回転などで幅が変わったら、ミドルの表示領域を新しい幅で測り直す
        if mediumViewport.width != size.width, selection != .medium {
            mediumViewport = .zero
            fittedHeight = nil
            selection = .medium
            return
        }
        guard selection == .medium else { return }
        if mediumViewport.width != size.width || mediumViewport.height < size.height {
            mediumViewport = size
        }
        fitList()
    }

    mutating func fitList() {
        guard 0 < listHeight, 0 < mediumViewport.height else { return }
        // タイトル行を含めても収まるときに縮め、ミドルに近ければ標準の高さを使う
        let minimumReduction: CGFloat = 12
        fittedHeight = listHeight + minimumReduction < mediumViewport.height
            ? (listHeight + titleAllowance).rounded(.up) : nil
        if selection != .large { selection = compactDetent }
    }

    mutating func expandForEditing(ifNeededFor contentHeight: CGFloat? = nil) {
        guard !expandedForEditing else { return }
        if let contentHeight {
            guard let fittedHeight, fittedHeight < (contentHeight + titleAllowance).rounded(.up) else { return }
        }
        expandedForEditing = true
        if selection != .large { selection = .medium }
    }

    mutating func returnToList(refit: Bool = true) {
        // 一覧に戻ったときだけ高さを戻し、ハンドルで広げた最大の高さは保つ
        expandedForEditing = false
        if selection != .large { selection = fittedDetent }
        if refit { fitList() }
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
