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
    private let compact: Bool
    private let selectionNote: LocalizedStringKey?
    private let helpText: LocalizedStringKey?
    let onSearchFocus: () -> Void
    let onSelect: (UUID) -> Void
    /// 名前だけで登録して ID を返す。失敗時は nil（追加画面で入力し直す）
    let onCreate: (String) -> UUID?
    let editor: (CatalogEditRequest) -> Editor

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var capsuleHeight: CGFloat = 32
    @State private var search = ""
    @State private var destination: Destination?
    @State private var addedID: UUID?
    private let addIconName = "plus.circle.fill"

    init(title: String, choices: [CatalogChoice], fixedChoice: CatalogChoice? = nil,
         selected: UUID? = nil, compact: Bool = false, selectionNote: LocalizedStringKey? = nil,
         helpText: LocalizedStringKey? = nil,
         onSearchFocus: @escaping () -> Void = {}, onSelect: @escaping (UUID) -> Void,
         onCreate: @escaping (String) -> UUID?,
         @ViewBuilder editor: @escaping (CatalogEditRequest) -> Editor) {
        self.title = title
        self.choices = choices
        self.fixedChoice = fixedChoice
        self.selected = selected
        self.compact = compact
        self.selectionNote = selectionNote
        self.helpText = helpText
        self.onSearchFocus = onSearchFocus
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
    // 記録フォームの店舗一覧は、商品タグと同じ間隔で並べる
    private var candidateSpacing: CGFloat { compact ? CompactCatalogSpacing.horizontal : 8 }
    private var candidateRowSpacing: CGFloat { compact ? CompactCatalogSpacing.vertical : 8 }
    private var capsuleMinHeight: CGFloat { compact ? CompactCatalogSpacing.minimumHeight : 44 }

    var body: some View {
        let available = available
        let visible = available.filter { choice in
            keyword.isEmpty || searchKey(choice.name).contains(keyword) || searchKey(choice.detail).contains(keyword)
        }
        Group {
            if compact {
                // 商品編集のタグ欄と同じフォーム行にして、区切り線と内側の余白を揃える
                Section {
                    searchBar.id(title)
                    candidateContent(visible, in: available)
                } header: {
                    heading
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        heading.padding(.horizontal, 16)
                        VStack(alignment: .leading, spacing: 10) {
                            searchBar
                            if !visible.isEmpty { Divider() }
                            candidateContent(visible, in: available)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .id(title)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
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
        .task(id: searchFocused) {
            guard searchFocused else { return }
            // キーボードの表示に合わせて検索欄と候補を画面内に収める
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if searchFocused {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.23)) { onSearchFocus() }
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 7) {
            panelHeading(LocalizedStringKey(title))
            Button {
                searchFocused = false
                destination = .help
            } label: {
                Image(systemName: "questionmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title)の選び方")
            Spacer()
            Button {
                searchFocused = false
                destination = .manage
            } label: {
                // アイコンと文字を近づけて一つのボタンとして表示する
                HStack(spacing: 4) {
                    Image(systemName: "square.and.pencil")
                    Text("編集")
                }
                .font(.footnote)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(title)を編集")
        }
        .frame(minHeight: compact ? nil : 34)
    }

    private var searchBar: some View {
        // 商品・タグと同じ検索欄を使い、Enterによる既存候補の選択は引き継ぐ
        CatalogSearchBar(text: $search, focused: $searchFocused, searchLabel: "\(title)を探して無ければ追加",
                         addLabel: "\(title)を追加", canAdd: canAdd, onSubmit: submit, onAdd: add)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }

    private func candidateContent(_ visible: [CatalogChoice], in available: [CatalogChoice]) -> some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 10) {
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
                AZFlowLayout(spacing: candidateSpacing, rowSpacing: candidateRowSpacing, alignment: .leading, packToFill: true) {
                    ForEach(visible) { choice in
                        CatalogCapsule(title: choice.label(in: available), selected: choice.id == selected,
                                       minHeight: capsuleMinHeight) {
                            searchFocused = false
                            onSelect(choice.id)
                        }
                    }
                }
            }
        }
        // 絞り込みで候補が減っても、入力中は2行分の高さを確保する
        .frame(maxWidth: .infinity,
               minHeight: searchFocused ? 2 * max(capsuleMinHeight, capsuleHeight) + candidateRowSpacing : nil,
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

private struct CatalogManagement<Editor: View>: View {
    let title: String
    let choices: [CatalogChoice]
    let editor: (CatalogEditRequest) -> Editor
    @Environment(\.dismiss) private var dismiss
    @State private var request: CatalogEditRequest?

    var body: some View {
        NavigationStack {
            List {
                if choices.isEmpty {
                    Text("登録済みの\(title)がありません").foregroundStyle(.secondary)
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
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("\(title)の編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("追加", systemImage: "plus") { request = CatalogEditRequest() }
                }
            }
            .sheet(item: $request) { editor($0) }
        }
    }
}
