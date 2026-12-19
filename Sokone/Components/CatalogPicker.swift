//
//  商品・店舗のカプセル選択
//  Packlin のタグ欄と同じ配置で検索、追加、編集を扱う
//

import Combine
import SwiftData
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

struct CatalogChoice: Identifiable, Hashable {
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
    @State private var choices: [CatalogChoice]
    private let reloadChoices: () -> [CatalogChoice]?
    private let fixedChoice: CatalogChoice?
    var selected: UUID?
    private let selectionNote: LocalizedStringKey?
    private let helpText: LocalizedStringResource?
    private let isManagingInParent: Bool
    let onSelect: (UUID) -> Void
    let checkAddition: () throws -> Void
    let editor: (CatalogEditRequest) -> Editor

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var searchFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var capsuleHeight: CGFloat = 32
    @State private var search = ""
    @State private var additionLimit: CatalogRegistrationLimit?
    @State private var showingCountError = false
    @State private var showingManagementHelp = false
    @State private var path: [Destination] = []
    @State private var sheetHeight = CatalogSheetHeight()
    private let addIconName = "plus.circle.fill"

    init(title: String, choices: [CatalogChoice], reloadChoices: @escaping () -> [CatalogChoice]?,
         fixedChoice: CatalogChoice? = nil,
         selected: UUID? = nil, selectionNote: LocalizedStringKey? = nil,
         helpText: LocalizedStringResource? = nil, isManagingInParent: Bool = false,
         onSelect: @escaping (UUID) -> Void,
         checkAddition: @escaping () throws -> Void,
         @ViewBuilder editor: @escaping (CatalogEditRequest) -> Editor) {
        self.title = title
        _choices = State(initialValue: choices)
        self.reloadChoices = reloadChoices
        self.fixedChoice = fixedChoice
        self.selected = selected
        self.selectionNote = selectionNote
        self.helpText = helpText
        self.isManagingInParent = isManagingInParent
        self.onSelect = onSelect
        self.checkAddition = checkAddition
        self.editor = editor
    }

    private var available: [CatalogChoice] {
        // 受け取った商品件数順を保ち、固定候補だけ先頭に置く
        (fixedChoice.map { [$0] } ?? []) + choices.filter { !$0.archived || $0.id == selected }
    }
    private var keyword: String { searchKey(search) }

    var body: some View {
        Group {
            if isManagingInParent {
                // 店舗の詳細とアーカイブも設定と同じナビゲーションで開く
                destinationPage(.manage)
                    .navigationDestination(for: Destination.self, destination: destinationPage)
            } else {
                NavigationStack(path: $path) {
                    pickerPage
                        .catalogLimitAlert("店舗登録の上限", limit: $additionLimit)
                        .alert("表示中の店舗数を確認できませんでした", isPresented: $showingCountError) {
                            Button("OK", role: .cancel) {}
                        }
                        .navigationDestination(for: Destination.self, destination: destinationPage)
                }
                .opaqueSheetBackground()
                .presentationDetents([sheetHeight.compactDetent, .large], selection: $sheetHeight.selection)
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
                .onChange(of: path.isEmpty) { _, atRoot in
                    guard atRoot else { return }
                    sheetHeight.returnToList(refit: !searchFocused)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CatalogChanges.didSave, object: context).receive(on: RunLoop.main)) { notification in
            // 店舗や記録の保存があれば、シート内の遷移を保ったまま候補を更新する
            guard !CatalogChanges.inNotification(notification).intersection([.stores, .records]).isEmpty,
                  let updated = reloadChoices() else { return }
            choices = updated
        }
    }

    private var pickerPage: some View {
        let available = available
        let visible = matchingChoices(in: available)
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                // 商品一覧と同じ背景で、検索と追加をひとまとめにする
                searchBar
                    .padding(6)
                    .background(SokonePalette(colorScheme: colorScheme).skyBackground, in: RoundedRectangle(cornerRadius: 24))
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
        .sokoneCanvasBackground()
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
                            .frame(width: 44, height: 44)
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
        case .manage:
            destinationScroll(destination, title: "店舗編集", showsEditIcon: true) {
                managementList(archived: false)
            }
            // タグ編集と同じく、ヘルプを一覧と同じシート内で開く
            .navigationDestination(isPresented: $showingManagementHelp) {
                managementHelpPage
            }
        case .archive:
            destinationScroll(destination, title: "アーカイブ") {
                managementList(archived: true)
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
            HelpTextPage(title: "店舗の選び方",
                         text: helpText ?? "検索欄に入力すると候補が絞られます\n\n一致する名前がなければ「追加」を押してください\n\n登録済みの情報は「編集」から変更できます")
        }
    }

    private func destinationScroll<Content: View>(_ destination: Destination, title: LocalizedStringKey,
                                                   showsEditIcon: Bool = false,
                                                   @ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            content()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if !isManagingInParent, path.last == destination {
                        sheetHeight.expandForEditing(ifNeededFor: height)
                    }
                }
        }
        .sokoneCanvasBackground()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsEditIcon {
                // 店舗編集の見出しにタグ編集と同じアイコンを添える
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 4) {
                        Label(title, systemImage: "square.and.pencil")
                            .labelStyle(.titleAndIcon)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        if destination == .manage {
                            Button { showingManagementHelp = true } label: {
                                Image(systemName: "questionmark.circle")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("店舗編集のヘルプ")
                        }
                    }
                }
            }
        }
    }

    private var managementHelpPage: some View {
        HelpTextPage(title: "店舗編集のヘルプ", text: """
            **店舗名の右の数字**
            その店舗で価格を記録した商品の数です。同じ商品を何度記録しても、1商品として数えます。
            店舗は商品数の多い順に並びます。アーカイブ一覧も同じ順です。

            **店舗をアーカイブする**
            店舗の編集画面で「アーカイブ」をオンにして保存すると、新しい記録の店舗候補から外れます。保存済みの記録には店舗名が残ります。候補に戻すには、店舗編集の末尾にある「アーカイブ」から店舗を開き、アーカイブをオフにして保存します。
            """)
    }

    private func open(_ destination: Destination) {
        searchFocused = false
        path.append(destination)
    }

    private var searchBar: some View {
        // 商品・タグと同じ検索欄を使い、Enterによる既存候補の選択は引き継ぐ
        CatalogSearchBar(text: $search, focused: $searchFocused, searchLabel: "店舗名・住所で検索",
                         addLabel: "\(title)を追加", onSubmit: submit, onAdd: openAddition)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }

    private func openAddition() {
        // 店舗の追加画面へ進む前に、表示中の登録枠を確認する
        searchFocused = false
        do {
            try checkAddition()
            open(.add(clean(search)))
        } catch let limit as CatalogRegistrationLimit {
            additionLimit = limit
        } catch {
            showingCountError = true
        }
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
                let addIcon = Text(Image(systemName: addIconName)).foregroundColor(.accentColor)
                Text("\(addIcon)をタップすれば追加できます")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityLabel("追加ボタンをタップすれば追加できます")
            } else {
                // 候補を空き幅に繰り上げず、折り返し後も利用件数順を保つ
                AZFlowLayout(spacing: CompactCatalogSpacing.horizontal, rowSpacing: CompactCatalogSpacing.vertical,
                             alignment: .leading) {
                    ForEach(visible) { choice in
                        CatalogCapsule(title: choice.label(in: available), selected: choice.id == selected,
                                       minHeight: CompactCatalogSpacing.minimumHeight, showsCheck: true) {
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
                NavigationLink(value: Destination.edit(choice.id)) {
                    // タグと同じ表示で、記録数ではなく商品数を示す
                    CatalogManagementLabel(name: choice.name, detail: choice.detail, productCount: choice.productCount)
                }
                .buttonStyle(.plain)
                if choice.id != visibleChoices.last?.id { Divider() }
            }
            if !archived {
                Divider()
                NavigationLink(value: Destination.archive) {
                    HStack {
                        Label("アーカイブ", systemImage: "archivebox")
                            .foregroundStyle(SokonePalette(colorScheme: colorScheme).skyText)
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
    // 店舗とタグは見た目より広い範囲をタップできるようにする
    static let minimumHeight: CGFloat = 44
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
    var showsCheck = false
    var horizontalInset: CGFloat = 12
    var verticalInset: CGFloat = 6
    var textFont: Font = .subheadline
    var action: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    var body: some View {
        if let action {
            Button(action: action) {
                capsule
                    // 文字の幅は変えず、描画の外側までタップできるようにする
                    .frame(minHeight: minHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else {
            // 商品の概要でタグを表示するときも同じ外観を使う
            capsule
        }
    }

    private var capsule: some View {
        // タグはレモン色、店舗などの選択は空色で示す
        let colors = SokonePalette(colorScheme: colorScheme)
        let foreground: Color = selected ? (style == .lemon ? .primary : colors.skyText) : (muted ? .secondary : .primary)
        let fill = selected ? (style == .lemon ? colors.tagSelection : colors.skySelection) : colors.controlSurface
        let border = style == .lemon ? colors.tagBorder : colors.skyText
        return Text(title)
            .font(textFont)
            .oneLineName()
            .foregroundStyle(foreground)
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, verticalInset)
            .background(fill, in: Capsule())
            .overlay { Capsule().strokeBorder(border.opacity(selected ? 0.85 : 0.42), lineWidth: selected ? 1.5 : 1) }
            .overlay(alignment: .topTrailing) {
                // 選択でカプセルの幅や折り返し位置を変えずに丸チェックを添える
                if showsCheck && selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, SokonePalette.actionBlue)
                        .background(.white, in: Circle())
                        .offset(x: 2, y: -3)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
    }
}
