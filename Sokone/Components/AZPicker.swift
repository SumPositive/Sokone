//
//  カスタムピッカー部品（和暦年齢メモ AgeMemo の AZPicker.swift から写したもの）
//  AZFlowLayout は既存の AZFlowLayout.swift を使う
//

import SwiftUI
import UIKit

private struct AZPickerSelectedLabelKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 選択中ボタンと候補一覧でラベルの見た目を分けるために使う
    var azPickerIsSelectedLabel: Bool {
        get { self[AZPickerSelectedLabelKey.self] }
        set { self[AZPickerSelectedLabelKey.self] = newValue }
    }
}

private extension DynamicTypeSize {
    /// UIKitの文字サイズ設定をSwiftUIのDynamicTypeSizeへ変換する
    init(uiContentSizeCategory category: UIContentSizeCategory) {
        switch category {
        case .extraSmall:
            self = .xSmall
        case .small:
            self = .small
        case .medium:
            self = .medium
        case .large:
            self = .large
        case .extraLarge:
            self = .xLarge
        case .extraExtraLarge:
            self = .xxLarge
        case .extraExtraExtraLarge:
            self = .xxxLarge
        case .accessibilityMedium:
            self = .accessibility1
        case .accessibilityLarge:
            self = .accessibility2
        case .accessibilityExtraLarge:
            self = .accessibility3
        case .accessibilityExtraExtraLarge:
            self = .accessibility4
        case .accessibilityExtraExtraExtraLarge:
            self = .accessibility5
        default:
            self = .large
        }
    }
}

/// 幅不足時のテキスト処理
enum AZPickerTextFitMode {
    /// 文字サイズを維持して複数行にする
    case wrap
    /// 1行表示を優先し、収まらない時だけ縮小する
    case scale(minimumScaleFactor: CGFloat = 0.50)
}

/// `AZDropdownPicker` のボタン右端に出すインジケータ
enum AZDropdownIndicator {
    /// インジケータを表示しない（デフォルト）
    case none
    /// 山型 chevron（展開で chevron.up、収納で chevron.down）
    case chevron
}

private extension View {
    /// Picker内テキストの幅不足時処理を適用する
    @ViewBuilder
    func azPickerTextFit(_ mode: AZPickerTextFitMode, alignment: TextAlignment) -> some View {
        switch mode {
        case .wrap:
            self
                .lineLimit(nil)
                .multilineTextAlignment(alignment)
                .fixedSize(horizontal: false, vertical: true)
        case .scale(let minimumScaleFactor):
            self
                .lineLimit(1)
                .minimumScaleFactor(minimumScaleFactor)
                .allowsTightening(true)
                .multilineTextAlignment(alignment)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// AZPicker共通の見た目設定
struct AZPickerStyle {
    /// 選択ボタン・候補枠・ラジオ項目の角丸
    var cornerRadius: CGFloat = 8
    /// 選択ボタンとラジオ全体パネルの背景色
    var panelBackground: Color = Color(.secondarySystemGroupedBackground)
    /// ドロップダウン候補と未選択ラジオ項目の背景色
    var optionBackground: Color = Color(.systemBackground)
    /// 選択中の候補・ラジオ項目に重ねるアクセント背景の濃さ
    var selectedBackgroundOpacity: Double = 0.14
    /// 通常時の選択ボタン・候補・ラジオ項目の枠線の濃さ
    var borderOpacity: Double = 0.35
    /// 選択中または展開中の枠線の濃さ
    var selectedBorderOpacity: Double = 0.55
    /// ドロップダウン候補一覧とラジオ全体パネルの外枠線の濃さ
    var panelBorderOpacity: Double = 0.28
    /// 選択ボタン・ラジオパネル・ラジオ項目の影の濃さ
    var shadowOpacity: Double = 0
    /// 選択ボタン・ラジオパネル・ラジオ項目の影のぼかし
    var shadowRadius: CGFloat = 0
    /// 選択ボタン・ラジオパネル・ラジオ項目の影の縦方向位置
    var shadowY: CGFloat = 0
    /// ドロップダウン候補一覧パネルの角丸
    var popoverCornerRadius: CGFloat = 10
    /// ドロップダウン候補一覧パネルの影の濃さ（吹き出し自身の背景に任せるので既定は影なし）
    var popoverShadowOpacity: Double = 0
    /// ドロップダウン候補一覧パネルの影のぼかし
    var popoverShadowRadius: CGFloat = 5
    /// ドロップダウン候補一覧パネルの影の縦方向位置
    var popoverShadowY: CGFloat = 2
    /// ドロップダウン各候補の枠内配置
    var dropdownOptionAlignment: Alignment = .center
    /// ドロップダウン候補一覧内で候補枠を並べる横方向基準
    var dropdownOptionStackAlignment: HorizontalAlignment = .center
    /// ドロップダウン各候補の複数行テキスト配置
    var dropdownOptionTextAlignment: TextAlignment = .center
    /// ドロップダウン候補一覧パネル内側の余白
    var dropdownPopoverPadding: CGFloat = 6
    /// ドロップダウン各候補枠内の左右余白
    var dropdownOptionHorizontalPadding: CGFloat = 10
    /// ドロップダウン各候補枠内の上下余白
    var dropdownOptionVerticalPadding: CGFloat = 8
    /// ドロップダウン（選択ボタン・候補）はカプセル形にする（Deferin と同じ見た目）。
    /// 縦に長いラベルなどカプセルが合わない所だけ false にして角丸四角へ戻す
    var dropdownUsesCapsule: Bool = true
    /// 選択ボタンの背景色
    var dropdownButtonBackground: Color = Color(.systemBackground).opacity(0.96)
    /// 選択ボタンの通常時の枠線の濃さ
    var dropdownButtonBorderOpacity: Double = 0.20
    /// 選択ボタンの影の濃さ・ぼかし・縦位置（ほんのり浮かせる）
    var dropdownButtonShadowOpacity: Double = 0.06
    var dropdownButtonShadowRadius: CGFloat = 1.5
    var dropdownButtonShadowY: CGFloat = 1
    /// 未選択候補の枠線の濃さ
    var dropdownOptionBorderOpacity: Double = 0.10
    /// 選択中候補の枠線の濃さ
    var dropdownSelectedOptionBorderOpacity: Double = 0.62
    /// 選択中候補に重ねるアクセント背景の濃さ
    var dropdownSelectedOptionBackgroundOpacity: Double = 0.16
    /// 折りたたみ時に表示する選択値の文字色。
    /// 候補一覧の選択中項目と同じアクセント色にして、現在値が一目で分かるようにする
    var dropdownSelectedValueColor: Color = .accentColor
    /// ラベル内で指定した色をそのまま使う
    var preservesLabelForegroundStyle: Bool = false
    /// 選択ボタン枠内の上下余白
    var collapsedVerticalPadding: CGFloat = 8
    /// ドロップダウン候補一覧だけに適用する文字サイズ範囲
    var dropdownPopoverDynamicTypeRange: ClosedRange<DynamicTypeSize> = DynamicTypeSize.xSmall...DynamicTypeSize.accessibility5
    /// ドロップダウン選択中表示と候補一覧の幅不足時処理
    var dropdownTextFitMode: AZPickerTextFitMode = .wrap
    /// 選択ボタン右端のインジケータデフォルトは非表示
    var dropdownIndicator: AZDropdownIndicator = .none
    /// 選択中の背景色（nil なら accentColor.opacity(selectedBackgroundOpacity)）
    var selectedBackgroundColor: Color? = nil
    /// 選択中の文字色（nil なら accentColor）
    var selectedForegroundColor: Color? = nil
    /// 選択中の枠線色（nil なら accentColor.opacity(selectedBorderOpacity)）
    var selectedBorderColor: Color? = nil
    /// 未選択の文字色（nil なら primary）
    var unselectedForegroundColor: Color? = nil
    /// 未選択の枠線色（nil なら secondary.opacity(borderOpacity)）
    var unselectedBorderColor: Color? = nil
    /// ボタン内の基本フォント
    var optionFont: Font = .subheadline
    /// ボタン内のウェイト上書き（nil なら 未選択=.regular / 選択中=.semibold）
    var optionWeight: Font.Weight? = nil

    /// 標準のフォーム向けスタイル
    static let form = AZPickerStyle()

    /// ドロップダウンの選択ボタン・候補の形
    var dropdownShape: AnyShape {
        dropdownUsesCapsule
            ? AnyShape(Capsule(style: .continuous))
            : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// ドロップダウンの幅不足時処理だけを差し替える
    func dropdownTextFitMode(_ mode: AZPickerTextFitMode) -> AZPickerStyle {
        var copy = self
        copy.dropdownTextFitMode = mode
        return copy
    }
}

/// SPM化を見据えた、Dynamic Type対応のプルダウンPicker
struct AZDropdownPicker<Option: Hashable & Identifiable, Label: View>: View {
    @State private var buttonFrame: CGRect = .zero
    let options: [Option]
    @Binding var selection: Option
    @Binding var isExpanded: Bool
    var minWidth: CGFloat = 180
    var popoverDynamicTypeSize: DynamicTypeSize?
    /// 選択ボタンを親の横幅いっぱいに広げる
    var fillsWidth: Bool = false
    var style: AZPickerStyle = .form
    @ViewBuilder let label: (Option) -> Label

    var body: some View {
        collapsedButton
            .azDropdownPopover(
                isPresented: $isExpanded,
                anchorFrame: $buttonFrame,
                backgroundColor: style.optionBackground,
                dynamicTypeSize: popoverDynamicTypeSize,
                dynamicTypeRange: style.dropdownPopoverDynamicTypeRange
            ) {
                expandedOptions
            }
            .zIndex(isExpanded ? 100 : 0)
    }

    private var popupOpensUpward: Bool {
        AZDropdownPopoverMetrics.opensUpward(anchorFrame: buttonFrame)
    }

    private var popupMaxHeight: CGFloat {
        let margin: CGFloat = 20
        let minimumHeight: CGFloat = 120
        return AZDropdownPopoverMetrics.maxHeight(anchorFrame: buttonFrame, margin: margin, minimumHeight: minimumHeight)
    }

    private var optionPanelWidth: CGFloat {
        max(minWidth, buttonFrame.width)
    }

    private var collapsedButton: some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                selectedLabel
                indicatorView
            }
            .padding(.horizontal, 10)
            .padding(.vertical, style.collapsedVerticalPadding)
            .frame(
                minWidth: minWidth,
                maxWidth: fillsWidth ? .infinity : nil,
                alignment: .center
            )
            .background(
                style.dropdownShape
                    .fill(style.dropdownButtonBackground)
            )
            .overlay(
                style.dropdownShape
                    .stroke(
                        isExpanded ? Color.accentColor.opacity(style.selectedBorderOpacity) : Color.secondary.opacity(style.dropdownButtonBorderOpacity),
                        lineWidth: isExpanded ? 1.2 : 1
                    )
            )
            .shadow(color: Color.black.opacity(style.dropdownButtonShadowOpacity), radius: style.dropdownButtonShadowRadius, x: 0, y: style.dropdownButtonShadowY)
        }
        .buttonStyle(.plain)
    }

    private var selectedLabel: some View {
        label(selection)
            .environment(\.azPickerIsSelectedLabel, true)
            // 現在値は太字にして、候補一覧の選択中項目と同じ見た目にする
            .font(style.optionFont.weight(style.optionWeight ?? .semibold))
            // ラベル側で色を決めている場合はそれを尊重する
            .foregroundStyle(style.preservesLabelForegroundStyle ? AnyShapeStyle(.foreground) : AnyShapeStyle(style.dropdownSelectedValueColor))
            .azPickerTextFit(style.dropdownTextFitMode, alignment: .center)
    }

    /// 選択ボタン右端のインジケータスタイル設定で非表示／chevron を切り替える
    @ViewBuilder
    private var indicatorView: some View {
        switch style.dropdownIndicator {
        case .none:
            EmptyView()
        case .chevron:
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down").dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
        }
    }

    private var expandedOptions: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: style.dropdownOptionStackAlignment, spacing: 4) {
                    ForEach(options) { option in
                        optionButton(option)
                            // 選択中行へスクロールできるよう、各オプションに id を付与する
                            .id(option.id)
                    }
                }
                .frame(minWidth: optionPanelWidth, alignment: style.dropdownOptionAlignment)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: popupMaxHeight)
            // ポップオーバーが描画された直後に、選択中の行を中央に表示するようスクロールする
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        proxy.scrollTo(selection.id, anchor: .center)
                    }
                }
            }
        }
        .padding(style.dropdownPopoverPadding)
        // 内部パネルの塗りと枠線は描かず、popover背景と候補枠だけを使う
        .shadow(
            color: Color.black.opacity(style.popoverShadowOpacity),
            radius: style.popoverShadowRadius,
            x: 0,
            y: style.popoverShadowY
        )
    }

    private func optionButton(_ option: Option) -> some View {
        let isSelected = selection == option
        return Button {
            selection = option
            withAnimation(.easeOut(duration: 0.12)) {
                isExpanded = false
            }
        } label: {
            AZDropdownOptionButton(
                isSelected: isSelected,
                minWidth: optionPanelWidth,
                style: style
            ) {
                label(option)
            }
        }
        .buttonStyle(.plain)
    }
}

@MainActor
enum AZDropdownPopoverMetrics {
    static func opensUpward(anchorFrame: CGRect) -> Bool {
        if anchorFrame == .zero {
            return true
        }
        let upperSpace = anchorFrame.minY
        let lowerSpace = UIScreen.main.bounds.height - anchorFrame.maxY
        return lowerSpace < upperSpace
    }

    static func maxHeight(
        anchorFrame: CGRect,
        margin: CGFloat = 20,
        minimumHeight: CGFloat = 120
    ) -> CGFloat {
        let upperSpace = max(minimumHeight, anchorFrame.minY - margin)
        let lowerSpace = max(minimumHeight, UIScreen.main.bounds.height - anchorFrame.maxY - margin)
        return opensUpward(anchorFrame: anchorFrame) ? upperSpace : lowerSpace
    }
}

struct AZDropdownPopoverModifier<PopoverContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var anchorFrame: CGRect
    var backgroundColor: Color
    var dynamicTypeSize: DynamicTypeSize?
    var dynamicTypeRange: ClosedRange<DynamicTypeSize>
    @ViewBuilder let popoverContent: () -> PopoverContent

    func body(content: Content) -> some View {
        content
            .popover(
                isPresented: $isPresented,
                attachmentAnchor: .rect(.bounds),
                arrowEdge: AZDropdownPopoverMetrics.opensUpward(anchorFrame: anchorFrame) ? .bottom : .top
            ) {
                popoverContent()
                    // popover内は親環境を失いやすいため、標準で文字サイズを明示適用する
                    .dynamicTypeSize(resolvedDynamicTypeSize)
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(backgroundColor)
                    // popoverの不透明背景を使い、内側パネルの角欠けを避ける
                    // 候補が吹き出しの丸い縁に寄らないよう、Deferin と同じ余白を取る
                    .padding(8)
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            // 表示位置を測って、上下の広い側へ吹き出す
                            anchorFrame = proxy.frame(in: .global)
                        }
                        .onChange(of: proxy.frame(in: .global)) { _, newValue in
                            anchorFrame = newValue
                        }
                }
            }
    }

    private var resolvedDynamicTypeSize: DynamicTypeSize {
        let baseSize: DynamicTypeSize
        if let dynamicTypeSize {
            baseSize = dynamicTypeSize
        } else {
            // 底値メモはアプリ内の文字サイズ設定を持たないため、端末の文字サイズに合わせる
            baseSize = DynamicTypeSize(uiContentSizeCategory: UIApplication.shared.preferredContentSizeCategory)
        }

        if baseSize < dynamicTypeRange.lowerBound {
            return dynamicTypeRange.lowerBound
        }
        if dynamicTypeRange.upperBound < baseSize {
            return dynamicTypeRange.upperBound
        }
        return baseSize
    }
}

extension View {
    func azDropdownPopover<PopoverContent: View>(
        isPresented: Binding<Bool>,
        anchorFrame: Binding<CGRect>,
        backgroundColor: Color = Color(.systemBackground),
        dynamicTypeSize: DynamicTypeSize? = nil,
        dynamicTypeRange: ClosedRange<DynamicTypeSize> = DynamicTypeSize.xSmall...DynamicTypeSize.accessibility5,
        @ViewBuilder content: @escaping () -> PopoverContent
    ) -> some View {
        modifier(
            AZDropdownPopoverModifier(
                isPresented: isPresented,
                anchorFrame: anchorFrame,
                backgroundColor: backgroundColor,
                dynamicTypeSize: dynamicTypeSize,
                dynamicTypeRange: dynamicTypeRange,
                popoverContent: content
            )
        )
    }
}

struct AZDropdownOptionButton<Label: View>: View {
    let isSelected: Bool
    var minWidth: CGFloat
    var lineLimit: Int? = nil
    var style: AZPickerStyle = .form
    @ViewBuilder let label: () -> Label

    var body: some View {
        label()
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .azPickerTextFit(style.dropdownTextFitMode, alignment: style.dropdownOptionTextAlignment)
            .lineLimit(lineLimit)
            .padding(.horizontal, style.dropdownOptionHorizontalPadding)
            .padding(.vertical, style.dropdownOptionVerticalPadding)
            .frame(minWidth: minWidth, maxWidth: .infinity, alignment: style.dropdownOptionAlignment)
            .background(
                style.dropdownShape
                    .fill(isSelected ? Color.accentColor.opacity(style.dropdownSelectedOptionBackgroundOpacity) : style.optionBackground)
            )
            .overlay(
                style.dropdownShape
                    .stroke(
                        isSelected ? Color.accentColor.opacity(style.dropdownSelectedOptionBorderOpacity) : Color.secondary.opacity(style.dropdownOptionBorderOpacity),
                        lineWidth: isSelected ? 1.2 : 1
                    )
            )
    }
}

/// Dynamic Typeで欠けにくいラジオボタン型の選択UI
struct AZRadioPicker<Option: Hashable & Identifiable, Label: View>: View {
    let options: [Option]
    @Binding var selection: Option
    var minOptionWidth: CGFloat = 96
    var maxOptionWidth: CGFloat = 240
    var horizontalPadding: CGFloat = 10
    var optionSpacing: CGFloat = 6
    var groupPadding: CGFloat = 6
    var wrapsOptions: Bool = true
    /// 折り返さない時に各候補を均等幅で横いっぱいに広げる
    var fillsWidth: Bool = false
    /// ラベルを必ず1行に収める。en の長い語が語中で折り返すのを防ぐ
    var keepsLabelOnOneLine: Bool = false
    var style: AZPickerStyle = .form
    @ViewBuilder let label: (Option) -> Label

    var body: some View {
        optionLayout
            .padding(groupPadding)
            .background(
                RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                    .fill(style.panelBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(style.panelBorderOpacity), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(style.shadowOpacity), radius: style.shadowRadius, x: 0, y: style.shadowY)
            .frame(maxWidth: wrapsOptions || fillsWidth ? .infinity : nil, alignment: .trailing)
    }

    @ViewBuilder
    private var optionLayout: some View {
        if wrapsOptions {
            AZFlowLayout(spacing: optionSpacing, rowSpacing: optionSpacing) {
                optionButtons
            }
        } else {
            HStack(spacing: optionSpacing) {
                optionButtons
            }
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .fixedSize(horizontal: !fillsWidth, vertical: false)
        }
    }

    private var optionButtons: some View {
        ForEach(options) { option in
            optionButton(option)
        }
    }

    private func optionButton(_ option: Option) -> some View {
        let isSelected = selection == option
        let selectedBg = style.selectedBackgroundColor ?? Color.accentColor.opacity(style.selectedBackgroundOpacity)
        let selectedFg = style.selectedForegroundColor ?? Color.accentColor
        let selectedBorder = style.selectedBorderColor ?? Color.accentColor.opacity(style.selectedBorderOpacity)
        let unselectedFg = style.unselectedForegroundColor ?? Color.primary
        let unselectedBorder = style.unselectedBorderColor ?? Color.secondary.opacity(style.borderOpacity)
        let weight = style.optionWeight ?? (isSelected ? .semibold : .regular)
        return Button {
            selection = option
        } label: {
            label(option)
                .font(style.optionFont)
                .fontWeight(weight)
                .foregroundStyle(isSelected ? selectedFg : unselectedFg)
                .lineLimit(fillsWidth || keepsLabelOnOneLine ? 1 : nil)
                .minimumScaleFactor(fillsWidth || keepsLabelOnOneLine ? 0.50 : 1)
                .allowsTightening(fillsWidth || keepsLabelOnOneLine)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: !fillsWidth && !keepsLabelOnOneLine)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 8)
                .frame(
                    minWidth: minOptionWidth,
                    maxWidth: fillsWidth ? .infinity : maxOptionWidth,
                    alignment: .center
                )
                .background(
                    RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                        .fill(isSelected ? selectedBg : style.optionBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                        .strokeBorder(
                            isSelected ? selectedBorder : unselectedBorder,
                            lineWidth: isSelected ? 1.25 : 1
                        )
                )
                .shadow(
                    color: Color.black.opacity(style.shadowOpacity),
                    radius: style.shadowRadius,
                    x: 0,
                    y: style.shadowY
                )
        }
        .buttonStyle(.plain)
    }
}

/// コントロール行を「見出し込み1行」「見出し＋操作部2段」の順に選ぶ
struct AZAdaptiveControlRow<Title: View, Control: View>: View {
    @ViewBuilder let title: () -> Title
    @ViewBuilder let control: () -> Control

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                title()
                Spacer(minLength: 8)
                control()
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 3) {
                title()
                control()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

/// ラジオ行を「見出し込み1行」「2段で選択肢1行」「選択肢折り返し」の順に選ぶ
struct AZAdaptiveRadioRow<Option: Hashable & Identifiable, Title: View, Label: View>: View {
    let options: [Option]
    @Binding var selection: Option
    var minOptionWidth: CGFloat = 96
    var maxOptionWidth: CGFloat = 240
    var horizontalPadding: CGFloat = 10
    var optionSpacing: CGFloat = 6
    var groupPadding: CGFloat = 6
    /// ラベルを必ず1行に収める。en の長い語が語中で折り返すのを防ぐ
    var keepsLabelOnOneLine: Bool = false
    var style: AZPickerStyle = .form
    @ViewBuilder let title: () -> Title
    @ViewBuilder let label: (Option) -> Label

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                title()
                Spacer(minLength: 8)
                radioGroup(wrapsOptions: false)
            }

            VStack(alignment: .leading, spacing: 3) {
                title()
                radioGroup(wrapsOptions: false)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 3) {
                title()
                radioGroup(wrapsOptions: true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private func radioGroup(wrapsOptions: Bool) -> some View {
        AZRadioPicker(
            options: options,
            selection: $selection,
            minOptionWidth: minOptionWidth,
            maxOptionWidth: maxOptionWidth,
            horizontalPadding: horizontalPadding,
            optionSpacing: optionSpacing,
            groupPadding: groupPadding,
            wrapsOptions: wrapsOptions,
            keepsLabelOnOneLine: keepsLabelOnOneLine,
            style: style
        ) { option in
            label(option)
        }
    }
}
