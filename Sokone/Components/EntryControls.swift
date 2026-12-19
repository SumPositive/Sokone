//
//  入力欄とヘルプ
//  Nenrin のテンキーと Packlin のプルダウン・ヘルプシートの操作を揃える
//

import SwiftUI
import UIKit

// 空色は操作と価格、レモン色はタグ、ミント色は買いどきに使う
struct SokonePalette {
    // 白文字を載せる主要操作の青をテンキーと記録追加で揃える
    static let actionBlue = Color(red: 0.04, green: 0.34, blue: 0.68)

    let colorScheme: ColorScheme

    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.06, green: 0.10, blue: 0.15, alpha: 1)
            : UIColor(red: 0.95, green: 0.98, blue: 1, alpha: 1)
    })

    var skyBackground: Color {
        colorScheme == .dark ? Color(red: 0.09, green: 0.18, blue: 0.25) : Color(red: 0.88, green: 0.96, blue: 1)
    }

    var skySelection: Color {
        colorScheme == .dark ? Color(red: 0.13, green: 0.30, blue: 0.43) : Color(red: 0.78, green: 0.91, blue: 1)
    }

    var skyText: Color {
        colorScheme == .dark ? Color(red: 0.59, green: 0.83, blue: 1) : Color(red: 0.04, green: 0.34, blue: 0.62)
    }

    var controlSurface: Color {
        colorScheme == .dark ? Color(red: 0.10, green: 0.16, blue: 0.23) : .white
    }

    var tagBackground: Color {
        // ダークは画面の地色と同じ紺系にし、黄色はタグの枠と選択色で示す
        colorScheme == .dark ? Color(red: 0.12, green: 0.18, blue: 0.27) : Color(red: 1, green: 0.96, blue: 0.80)
    }

    var tagSelection: Color {
        colorScheme == .dark ? Color(red: 0.39, green: 0.29, blue: 0.10) : Color(red: 1, green: 0.85, blue: 0.41)
    }

    var tagBorder: Color {
        colorScheme == .dark ? Color(red: 0.94, green: 0.76, blue: 0.39) : Color(red: 0.69, green: 0.49, blue: 0.13)
    }

    var buyTimeBackground: Color {
        colorScheme == .dark ? Color(red: 0.12, green: 0.26, blue: 0.21) : Color(red: 0.87, green: 0.97, blue: 0.93)
    }

    var buyTimeText: Color {
        colorScheme == .dark ? Color(red: 0.54, green: 0.88, blue: 0.71) : Color(red: 0.07, green: 0.38, blue: 0.25)
    }

    var chartBackground: Color {
        colorScheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : .white
    }
}

/// アプリ全体の LabeledContent の見た目。標準は大きな文字で2行に分かれると値を左に寄せるため、
/// 見出しと値が1行に入らないときは見出しの下に回し、値を右端にそろえる
struct AdaptiveLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        AZAdaptiveControlRow {
            // 見出しに補足の行がある場合も縦に重ねる
            VStack(alignment: .leading, spacing: 2) { configuration.label }
        } control: {
            // 標準と同じく値は控えめな色にし、値の側で指定した色はそのまま使う
            configuration.content.foregroundStyle(.secondary)
        }
        // 見出しにヘルプボタンを含む行があるため、読み上げ要素はまとめない
    }
}

/// 設定の「外観モード」。「自動」は端末のライト・ダークに合わせる
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appearanceMode"

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .system: "自動"
        case .light: "ライト"
        case .dark: "ダーク"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

private struct AppearanceModeApplier: ViewModifier {
    @AppStorage(AppearanceMode.storageKey) private var mode = AppearanceMode.system

    func body(content: Content) -> some View {
        content
            .onChange(of: mode, initial: true) { apply() }
            // 起動直後にウインドウがまだ無かった場合も、画面が有効になった時点で外観をそろえる
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in apply() }
    }

    private func apply() {
        // preferredColorScheme(nil) では表示中のシートが「自動」に戻らないことがあるため、
        // ウインドウ単位で指定し、シートやアラートも同じ外観にそろえる
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = mode.interfaceStyle }
        }
    }
}

extension View {
    /// 設定の外観モードをアプリ全体に適用する
    func appliesAppearanceMode() -> some View {
        modifier(AppearanceModeApplier())
    }

    // 画面とシートの地色を揃え、一覧のカードには標準の行背景を残す
    func sokoneListBackground() -> some View {
        scrollContentBackground(.hidden)
            .sokoneCanvasBackground()
    }

    /// 画面の地色。シート内では、遷移中に前の画面が透けないよう不透明のまま、上端のグラデーションも描く
    func sokoneCanvasBackground(_ color: Color = SokonePalette.canvas) -> some View {
        modifier(CanvasBackground(color: color))
    }

    func opaqueSheetBackground(_ color: UIColor? = nil) -> some View {
        environment(\.isSokoneSheet, true)
            .presentationBackground { SheetBackground(color: color.map { Color(uiColor: $0) } ?? SokonePalette.canvas) }
    }

    /// 店名・商品名は折り返さず省略もせず、1行に収まるまで文字を縮める
    func oneLineName() -> some View {
        lineLimit(1).minimumScaleFactor(0.5).allowsTightening(true)
    }
}

extension EnvironmentValues {
    // シート内の画面かどうか。地色にシート上端のグラデーションを含めるかを決める
    @Entry var isSokoneSheet = false
}

private struct CanvasBackground: ViewModifier {
    let color: Color
    @Environment(\.isSokoneSheet) private var isSheet

    func body(content: Content) -> some View {
        content.background {
            Group {
                if isSheet { SheetBackground(color: color) } else { color }
            }
            .ignoresSafeArea()
        }
    }
}

// シートの地色。背後の画面と同じ地色でも境目が分かるよう、上端に空色のグラデーションを重ねる
private struct SheetBackground: View {
    let color: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .top) {
            color
            // 線を引かず、上から下へ薄くなる空色で境目を示す。ダークは明るい空色、ライトは濃い空色を重ねる
            let edge = SokonePalette(colorScheme: colorScheme).skyText
            let strength: (top: Double, middle: Double) = colorScheme == .dark ? (0.42, 0.14) : (0.16, 0.05)
            LinearGradient(colors: [edge.opacity(strength.top), edge.opacity(strength.middle), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 96)
        }
        .accessibilityHidden(true)
    }
}

// 記録フォームと記録一覧で、月日を強調する日付表示を共通化する
struct RecordDateText: View {
    let date: Date
    var monthDayFont: Font = .caption
    var secondaryFont: Font = .caption
    var monthDayColor: Color = .primary

    var plainText: String {
        let parts = RecordDay.displayParts(date)
        return "\(parts.year) \(parts.monthDay) \(parts.weekday)"
    }

    var body: some View {
        let parts = RecordDay.displayParts(date)
        // 大きな文字でも1行に収める。幅が足りなければ年から先に、最小まで縮める
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: parts.year).font(secondaryFont).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.1)
            Text(verbatim: parts.monthDay).font(monthDayFont.bold()).foregroundStyle(monthDayColor).oneLineName()
                .layoutPriority(2)
            Text(verbatim: parts.weekday).font(secondaryFont).foregroundStyle(.secondary).oneLineName()
                .layoutPriority(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(plainText)
    }
}

/// 価格の推移と記録画面で、商品名とメモの表示を揃える
struct ProductSummary: View {
    let name: String
    let memo: String?
    var announcesProduct = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.headline).oneLineName()
                .accessibilityLabel(announcesProduct ? Text("商品 \(name)") : Text(name))
            // メモは行数を制限せず、横幅に合わせて折り返す
            if let memo, !memo.isEmpty {
                Text(memo).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// 記録入力・一覧・グラフの詳細で容量換算の表示を揃える
struct CapacityPriceCaption: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .oneLineName()
    }
}

/// 商品一覧と記録一覧で、並べ替えボタンの外観と選択状態の表示を揃える
struct SortControls<Option: Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme
    let options: [Option]
    let selection: Option
    let ascending: Bool?
    let title: (Option) -> LocalizedStringKey
    // 商品一覧は片手で押しやすい高さを指定できる
    var minimumButtonHeight: CGFloat = 28
    let onSelect: (Option) -> Void

    var body: some View {
        // 空色の台に明るいボタンを置き、選択中の項目を濃い空色で示す
        let colors = SokonePalette(colorScheme: colorScheme)
        return HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                let direction = selected ? ascending : nil
                Button {
                    onSelect(option)
                } label: {
                    HStack(spacing: 4) {
                        Text(title(option)).oneLineName()
                        if let direction {
                            Image(systemName: "line.3.horizontal.decrease")
                                .font(.caption.weight(.bold))
                                .scaleEffect(x: 1, y: direction ? -1 : 1)
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? colors.skyText : Color.primary)
                    .padding(.horizontal, 4)
                    // ラベルの上下に少し余裕を持たせ、大きな文字では高さを広げる
                    .frame(maxWidth: .infinity, minHeight: minimumButtonHeight)
                    .background {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(selected ? colors.skySelection : colors.controlSurface)
                            .shadow(color: colors.skyText.opacity(0.12), radius: 1, y: 1)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(colors.skyText.opacity(selected ? 0.48 : 0.18))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityValue(direction.map { $0 ? Text("昇順") : Text("降順") } ?? Text(""))
            }
        }
        .padding(3)
        .background(colors.skyBackground, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(colors.skyText.opacity(0.25)) }
    }
}

/// 店名・商品名の入力欄。長い名前は欄の幅に収まるまで文字を縮め、1行で全体を見せる
struct OneLineNameField: View {
    let title: String
    @Binding var text: String
    var prompt: Text?
    // フォーカスは呼び出し元が管理し、名前欄の見た目だけを共通化する
    var isFocused = false
    var hasError = false
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17
    @State private var available: CGFloat = 0
    @State private var natural: CGFloat = 0

    var body: some View {
        let scale = 0 < available && available < natural ? max(0.5, available / natural) : 1
        let colors = SokonePalette(colorScheme: colorScheme)
        let border = hasError ? Color.red : (isFocused ? colors.skyText : Color.clear)
        let shape = RoundedRectangle(cornerRadius: 10)
        TextField(title, text: $text, prompt: prompt)
            .textFieldStyle(.plain)
            .font(.system(size: bodySize * scale, weight: .medium))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
            // 元の大きさで書いたときの幅を測り、欄の幅との比で縮める
            .background(alignment: .leading) {
                Text(text)
                    .font(.system(size: bodySize, weight: .medium))
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width + 4 } action: { natural = $0 }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .background(colors.skyBackground, in: shape)
            .overlay { shape.strokeBorder(border, lineWidth: 1.5).allowsHitTesting(false) }
    }
}

/// 金額を表示用の Text にする。小数部だけ周りの文字より一回り小さくする（例: 1,128.6円 の「.6」）
func yenText(_ value: Decimal) -> Text { decimalText(yen(value)) }

/// 文字列中の数字の小数部（「.」とそれに続く数字）だけを一回り小さくした Text にする
func decimalText(_ string: String) -> Text {
    var result = Text(verbatim: "")
    var plain = ""
    var index = string.startIndex
    while index < string.endIndex {
        let character = string[index]
        let next = string.index(after: index)
        // 数字に挟まれた「.」から、続く数字の終わりまでを小数部とみなす
        if character == ".", next < string.endIndex, string[next].isNumber,
           let previous = plain.last, previous.isNumber {
            var end = next
            while end < string.endIndex, string[end].isNumber { end = string.index(after: end) }
            result = result + Text(verbatim: plain) + Text(verbatim: String(string[index..<end])).textScale(.secondary)
            plain = ""
            index = end
        } else {
            plain.append(character)
            index = next
        }
    }
    return result + Text(verbatim: plain)
}

func yenText(_ value: Int) -> Text { yenText(Decimal(value)) }

// 商品メモと記録メモの入力欄を共通化する
struct MemoField: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var text: String
    let limit: Int
    var expandsWithText = false

    var body: some View {
        Group {
            if expandsWithText {
                // 記録メモはフォーム行の横幅をそのまま使い、空欄なら1行分にする
                ExpandingMemoInput(text: $text, limit: limit,
                                   textColor: UIColor(SokonePalette(colorScheme: colorScheme).skyText))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("メモ").foregroundStyle(.secondary)
                                .padding(.top, ExpandingMemoInput.verticalInset)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            } else {
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 80)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("メモ").foregroundStyle(.secondary)
                                .padding(.leading, 5)
                                .padding(.top, 8)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(SokonePalette(colorScheme: colorScheme).skyBackground, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .accessibilityLabel("メモ")
        .onChange(of: text) { _, value in
            // 改行や絵文字を含め、Swiftの文字単位で上限まで保持する
            if !expandsWithText, limit < value.count { text = String(value.prefix(limit)) }
        }
    }
}

// 日本語の変換を保持し、折り返しや改行に合わせて記録メモ欄を広げる
private struct ExpandingMemoInput: UIViewRepresentable {
    static let verticalInset: CGFloat = 10
    @Binding var text: String
    let limit: Int
    let textColor: UIColor

    func makeCoordinator() -> Coordinator { Coordinator(field: self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = textColor
        view.accessibilityLabel = String(localized: "メモ")
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        // プレースホルダーと入力文字の位置をフォーム行の左端で揃える
        view.textContainerInset = UIEdgeInsets(top: Self.verticalInset, left: 0, bottom: Self.verticalInset, right: 0)
        view.textContainer.lineFragmentPadding = 0
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.field = self
        // 変換中の下線付き文字やカーソルをSwiftUI側から上書きしない
        guard view.markedTextRange == nil else { return }
        // ライト・ダークの切り替えに合わせ、入力文字だけを青系にする
        if view.textColor != textColor { view.textColor = textColor }
        if view.text != text { view.text = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, 0 < width else { return nil }
        let fittingSize = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let minimumHeight = (uiView.font?.lineHeight ?? 0) + uiView.textContainerInset.top + uiView.textContainerInset.bottom
        return CGSize(width: width, height: ceil(max(minimumHeight, fittingSize.height)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var field: ExpandingMemoInput

        init(field: ExpandingMemoInput) { self.field = field }

        func textViewDidChange(_ textView: UITextView) { updateText(from: textView) }

        func textViewDidChangeSelection(_ textView: UITextView) {
            // 変換候補の確定で文字列が変わらない場合も上限を適用する
            guard textView.markedTextRange == nil, field.limit < (textView.text?.count ?? 0) else { return }
            updateText(from: textView)
        }

        private func updateText(from textView: UITextView) {
            let entered = textView.text ?? ""
            // 未確定の変換を切り詰めず、文字数の上限は確定後に適用する
            let value = textView.markedTextRange == nil ? String(entered.prefix(field.limit)) : entered
            if value != entered {
                let cursor = min(textView.selectedRange.location, value.utf16.count)
                textView.text = value
                textView.selectedRange = NSRange(location: cursor, length: 0)
            }
            if field.text != value { field.text = value }
            textView.invalidateIntrinsicContentSize()
        }
    }
}

// 商品一覧と価格の推移で、淡い背景でも読みやすい見出しを使う
struct CatalogHeading: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).font(.subheadline.weight(.semibold))
            .foregroundStyle(SokonePalette(colorScheme: colorScheme).skyText)
            .accessibilityAddTraits(.isHeader)
    }
}

// 店舗とタグの編集一覧で、商品数と編集先への矢印を同じ位置に揃える
struct CatalogManagementLabel: View {
    let name: String
    var detail: String = ""
    let productCount: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: name).font(.body.weight(.medium)).foregroundStyle(.primary)
                if !detail.isEmpty {
                    Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text("\(productCount)件")
                .font(.footnote.weight(.semibold)).monospacedDigit()
                .foregroundStyle(colors.skyText)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(colors.skyBackground, in: Capsule())
                .fixedSize()
                .accessibilityLabel("\(productCount)件の商品")
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
}

// アーカイブの説明と切り替えは別々の操作にし、文字が大きいときは折り返す
struct CatalogArchiveRow: View {
    @Binding var archived: Bool
    let showHelp: () -> Void
    private let title: LocalizedStringKey = "アーカイブ（非表示にする）"

    var body: some View {
        HStack(spacing: 4) {
            Text(title).fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            Button(action: showHelp) {
                Image(systemName: "questionmark.circle")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("アーカイブのヘルプ")
            Spacer(minLength: 0)
            Toggle(title, isOn: $archived).labelsHidden().fixedSize()
        }
        .frame(minHeight: 48)
    }
}

// 削除は保存や編集から離し、記録と同じ赤いゴミ箱で示す
struct CatalogDeleteButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Label(title, systemImage: "trash")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// 商品・タグ・店舗のパネル見出しを同じ書式で表示する
func panelHeading(_ title: LocalizedStringKey) -> some View {
    Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
}

// 編集画面で戻る矢印と、変更を破棄する二段階の操作を共通化する
struct EditorNavigation: ViewModifier {
    let title: LocalizedStringKey
    var titleIcon: String? = nil
    let hasChanges: Bool
    var showsCloseButton = false
    let canSave: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    @State private var isDiscardArmed = false
    @State private var resetTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .navigationTitle(isDiscardArmed ? LocalizedStringKey("") : title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(hasChanges)
            .interactiveDismissDisabled(hasChanges)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                if !isDiscardArmed, let titleIcon {
                    // アイコン付きのタイトルも見出しとして読み上げる
                    ToolbarItem(placement: .principal) {
                        Label(title, systemImage: titleIcon)
                            .labelStyle(.titleAndIcon)
                            .font(.headline)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if hasChanges {
                        Button(action: handleCancel) {
                            Text(isDiscardArmed ? "保存せずに閉じる" : "キャンセル")
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .padding(.horizontal, isDiscardArmed ? 16 : 0)
                        }
                        .tint(isDiscardArmed ? .red : .accentColor)
                    } else if showsCloseButton {
                        Button(action: onCancel) {
                            Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
                                .imageScale(.large).symbolRenderingMode(.hierarchical)
                        }
                    }
                }
                if !isDiscardArmed {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存", action: onSave).disabled(!canSave)
                    }
                }
            }
            .background {
                if isDiscardArmed { EditorDiscardTapObserver(onTap: disarmDiscard) }
            }
            .onChange(of: hasChanges) { _, changed in if !changed { disarmDiscard() } }
            .onDisappear(perform: disarmDiscard)
    }

    private func handleCancel() {
        if isDiscardArmed {
            resetTask?.cancel()
            onCancel()
        } else {
            // クレメモと同じく、2秒間だけ破棄を確定できるようにする
            withAnimation(.easeInOut(duration: 0.15)) { isDiscardArmed = true }
            resetTask = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                disarmDiscard()
            }
        }
    }

    private func disarmDiscard() {
        resetTask?.cancel()
        resetTask = nil
        guard isDiscardArmed else { return }
        withAnimation(.easeInOut(duration: 0.15)) { isDiscardArmed = false }
    }
}

// 画面内の通常操作を妨げず、破棄ボタン以外のタップで確認を解除する
private struct EditorDiscardTapObserver: UIViewRepresentable {
    let onTap: () -> Void

    func makeUIView(context: Context) -> TapView {
        let view = TapView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: TapView, context: Context) {
        view.onTap = onTap
    }

    static func dismantleUIView(_ view: TapView, coordinator: ()) {
        view.removeObserver()
    }

    final class TapView: UIView, UIGestureRecognizerDelegate {
        var onTap: () -> Void = {}
        private var observer: UITapGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            removeObserver()
            guard let window else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            observer = tap
        }

        func removeObserver() {
            if let observer { observer.view?.removeGestureRecognizer(observer) }
            observer = nil
        }

        @objc private func tapped() {
            // タップ先のボタン処理が終わってから確認を解除する
            DispatchQueue.main.async { [weak self] in self?.onTap() }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UINavigationBar || current is UIToolbar { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

struct NumberField: View {
    let title: String
    @Binding var value: String
    var unit = "円"
    var decimal = false
    var minimum: Decimal = 0
    var maximum: Decimal? = nil
    var onConfirm: () -> Void = {}
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            LabeledContent(title) {
                HStack(spacing: 4) {
                    Text(value.isEmpty ? "入力" : value)
                        .monospacedDigit()
                        .foregroundStyle(value.isEmpty ? Color.secondary : Color.accentColor)
                    if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showing) {
            NumberEntrySheet(title: title, value: value, unit: unit, decimal: decimal, minimum: minimum, maximum: maximum) { text in
                value = text
                showing = false
                onConfirm()
            }
            .presentationDragIndicator(.visible)
        }
    }
}

private struct NumberEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let unit: String
    let decimal: Bool
    let minimum: Decimal
    let maximum: Decimal?
    let onConfirm: (String) -> Void
    @State private var input: String
    @State private var replace = true

    init(title: String, value: String, unit: String, decimal: Bool, minimum: Decimal, maximum: Decimal?,
         onConfirm: @escaping (String) -> Void) {
        self.title = title
        self.unit = unit
        self.decimal = decimal
        self.minimum = minimum
        self.maximum = maximum
        self.onConfirm = onConfirm
        _input = State(initialValue: value)
    }

    private var canConfirm: Bool {
        // 空欄は消去として扱い、数値を確定するときだけ下限も確認する
        guard !input.isEmpty, let maximum else { return true }
        return PriceEntryLimits.allowsInput(input, minimum: minimum, maximum: maximum, decimal: decimal)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        Spacer()
                        Text(input.isEmpty ? "—" : input)
                            .font(.largeTitle.bold().monospacedDigit())
                            .foregroundStyle(replace ? Color.secondary : Color.primary)
                        Text(unit).foregroundStyle(.secondary)
                        Spacer()
                        Button("消去") { input = ""; replace = false }
                    }
                    if !canConfirm, let maximum {
                        Text("\(minimum.formatted())〜\(maximum.formatted())\(unit)で入力してください")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    NumericKeypad(trailingKey: .auxiliary(title: decimal ? "." : "00", disabled: decimal && !replace && input.contains("."))) { key in
                        handle(key)
                    }
                }
                .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完了") {
                        onConfirm(input.last == "." ? String(input.dropLast()) : input)
                    }
                    .fontWeight(.semibold)
                    .disabled(!canConfirm)
                }
            }
        }
        .presentationDetents([.fraction(0.65), .large])
        .opaqueSheetBackground()
    }

    private func handle(_ key: NumericKeypadKey) {
        switch key {
        case .delete:
            replace = false
            if !input.isEmpty { input.removeLast() }
        case .digit(let digit): append(String(digit))
        case .auxiliary(let value): append(value)
        // この入力欄は符号の反転を使わない
        case .toggleSign: break
        }
    }

    private func append(_ value: String) {
        let base = replace || (input == "0" && value != ".") ? "" : input
        let next: String
        if value == "." {
            guard decimal, !base.contains(".") else { return }
            next = base.isEmpty ? "0." : base + "."
        } else {
            next = base.isEmpty && value == "00" ? "0" : base + value
        }
        // 上限を指定した価格関連の欄は、1キーごとに入力値を確認する
        if let maximum {
            guard PriceEntryLimits.allowsInput(next, maximum: maximum, decimal: decimal) else { return }
        } else {
            guard next.filter(\.isNumber).count <= (decimal ? 12 : 9) else { return }
        }
        replace = false
        input = next
    }
}

struct Dropdown<Option: Hashable>: View {
    let title: String
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { Text(title); Spacer(); menu }
            VStack(alignment: .leading) { Text(title); menu }
        }
    }

    private var menu: some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    if option == selection {
                        Label(label(option), systemImage: "checkmark")
                    } else {
                        Text(label(option))
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text(label(selection)).fontWeight(.semibold)
                Image(systemName: "chevron.down").font(.caption.bold())
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(.background, in: Capsule())
            .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.35)) }
        }
        .accessibilityLabel(title)
        .accessibilityValue(label(selection))
    }
}

struct Chip: View {
    let title: String
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .foregroundStyle(selected ? Color(uiColor: .systemBackground) : Color.primary)
                .padding(.horizontal, 13)
                .frame(minHeight: 44)
                .background(selected ? Color.primary : Color.accentColor.opacity(0.09), in: Capsule())
                .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.35)) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// カレンダーと写真の前後移動は、端でも同じ位置にボタンを保つ
struct SheetStepButton: View {
    let forward: Bool
    let label: Text
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        Button(action: action) {
            Image(systemName: forward ? "chevron.forward" : "chevron.backward")
                .font(.body.weight(.semibold))
                .foregroundStyle(enabled ? colors.skyText : Color.secondary)
                .frame(width: 36, height: 36)
                .background(enabled ? colors.skyBackground : Color.secondary.opacity(0.08), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// 翻訳後の文章を見出しごとにまとめ、本文の改行や挿入した件数を保つ
private struct HelpTextContent: View {
    let text: LocalizedStringResource
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private struct SectionText {
        var heading: String?
        var lines: [String] = []
    }

    private var sections: [SectionText] {
        var resource = text
        resource.locale = locale
        var result: [SectionText] = []
        for line in String(localized: resource).components(separatedBy: "\n") {
            if 4 < line.count, line.hasPrefix("**"), line.hasSuffix("**") {
                result.append(SectionText(heading: String(line.dropFirst(2).dropLast(2))))
            } else {
                // 見出しのない短いヘルプも同じカードに表示する
                if result.isEmpty { result.append(SectionText()) }
                result[result.count - 1].lines.append(line)
            }
        }
        return result
    }

    var body: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        let items = sections
        VStack(alignment: .leading, spacing: 12) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                VStack(alignment: .leading, spacing: 8) {
                    if let heading = item.heading {
                        Text(verbatim: heading)
                            .font(.headline)
                            .foregroundStyle(colors.skyText)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Text(verbatim: item.lines.joined(separator: "\n").trimmingCharacters(in: .newlines))
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(colors.controlSurface, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

struct HelpTextPage: View {
    let title: LocalizedStringKey
    let text: LocalizedStringResource

    var body: some View {
        // シート内の遷移では既存の戻るボタンと高さを使う
        ScrollView {
            HelpTextContent(text: text)
        }
        .scrollBounceBehavior(.basedOnSize)
        .sokoneCanvasBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HelpTextSheet: View {
    let title: LocalizedStringKey
    let text: LocalizedStringResource
    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 0
    @State private var selectedDetent = PresentationDetent.medium

    private var fittedDetent: PresentationDetent {
        guard 0 < contentHeight else { return .medium }
        // 本文の実測値にナビゲーションバーとハンドルの分を加える
        return .height(min(contentHeight + 68, UIScreen.main.bounds.height * 0.9))
    }

    var body: some View {
        NavigationStack {
            // 長い説明を読んでいる途中でも上端から閉じられる
            ScrollView {
                HelpTextContent(text: text)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        guard 0 < height else { return }
                        contentHeight = height
                        if selectedDetent != .large { selectedDetent = fittedDetent }
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .sokoneCanvasBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
                    }
                }
            }
        }
        .presentationDetents([fittedDetent, .large], selection: $selectedDetent)
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .opaqueSheetBackground()
    }
}
