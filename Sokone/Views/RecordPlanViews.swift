// 記録数が上限に達したときの案内と、設定のプラン選択

import Combine
import StoreKit
import SwiftData
import SwiftUI

// 設定のヘルプで、上限に達した後の記録の入れ替えを説明する
private let rollingRecordExplanation: LocalizedStringResource =
    "上限に達した商品も、記録を入れ替えて使い続けられます。新しい記録を保存するたびに、その商品の最も古い1件を削除します。"

// 購入前と利用中に同じ特典を表示し、写真の枚数はプランの上限に合わせる
private let premiumBenefits: LocalizedStringKey =
    """
    広告なし
    件数の制限なし（端末の容量まで）
    写真は記録ごとに\(RecordPlan.plus.photoLimit)枚まで
    iCloud Driveに日付付きバックアップを自動保存し、最新\(AutomaticBackup.generationCount)世代を残せます。
    """

extension RecordPlan {
    var title: LocalizedStringKey {
        switch self {
        case .free: "広告なし"
        case .advertising: "広告付き"
        case .plus: "プレミアム"
        }
    }

    var planAllowance: LocalizedStringKey {
        // プラン説明には、商品1件あたりの記録上限を使う
        guard let limit = recordLimitPerProduct, let catalogLimit else { return "件数制限なし" }
        // 登録上限と記録上限を別の行にし、最後に使い方を添える
        let recommendation: LocalizedStringKey = self == .free
            ? "嗜好品の価格チェックにちょうどいいプランです。"
            : "リピート買いの価格チェックにちょうどいいプランです。"
        return "商品・店舗は各\(catalogLimit)件まで\n記録は商品ごとに\(limit)件まで\n\(Text(recommendation))"
    }
}

extension View {
    // 同じ上限メッセージを、追加・編集の各画面で表示する
    func catalogLimitAlert(_ title: LocalizedStringKey, limit: Binding<CatalogRegistrationLimit?>,
                           forUnarchiving: Bool = false) -> some View {
        alert(title, isPresented: Binding(get: { limit.wrappedValue != nil },
                                          set: { if !$0 { limit.wrappedValue = nil } }),
              presenting: limit.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { limit in
            Text(verbatim: limit.message(forUnarchiving: forUnarchiving))
        }
    }
}

struct RecordLimitSheet: View {
    let offer: RecordPlanStore.Offer
    @Environment(RecordPlanStore.self) private var plans

    var body: some View {
        let limit = offer.plan.recordLimitPerProduct ?? offer.count
        let overLimit = limit < offer.count
        return NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        // 現在の件数と上限を示し、直下の選択肢へ案内する
                        Text("現在\(offer.count)件／上限\(limit)件")
                            .font(.headline)
                        Text("記録を追加するには、以下のいずれかの方法を選んでください。")
                    }
                }
                Section {
                    Button {
                        if overLimit {
                            plans.cancelRecordOffer()
                        } else {
                            // この商品の入れ替えに同意してから記録入力へ進む
                            plans.choose(offer.plan, allowingReplacementFor: offer.productID)
                            plans.offer = nil
                        }
                    } label: {
                        if overLimit {
                            // 手動で整理するときの上限を現在のプランに合わせる
                            PlanOption(title: "手動で削除して\(limit)件以下にする")
                        } else {
                            // 広告なし・広告付きとも、保存時にこの商品の古い記録を削除することを案内する
                            PlanOption(title: offer.plan == .free ? "広告なしで続ける" : "広告付きで続ける",
                                       detail: "新しい記録を保存すると、この商品の最も古い記録を1件削除します。",
                                       detailColor: .primary)
                        }
                    }
                    .disabled(!plans.canConfirmFreePlan)
                    // 手動整理の次にバックアップによる圧縮を案内する
                    if overLimit {
                        BackupExportRow(overLimit: offer)
                    }
                    if offer.plan == .free {
                        Button {
                            // バナーの読み込み結果にかかわらず、選択した時点で広告付きの上限を適用する
                            plans.choose(.advertising)
                            plans.offer = nil
                        } label: {
                            PlanOption(title: "広告付きプランに変更する",
                                       detail: RecordPlan.advertising.planAllowance, detailColor: .primary)
                        }
                        .disabled(!plans.canConfirmFreePlan)
                    }
                    PlusPurchaseRow(isPlanChange: true)
                }
                if !plans.canConfirmFreePlan {
                    Section {
                        Button("購入状況を再確認") { Task { await plans.refreshEntitlement() } }
                            .disabled(plans.isCheckingPurchase)
                    }
                }
            }
            .sokoneListBackground()
            .listSectionSpacing(.custom(12))
            .navigationTitle("記録の上限")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル", action: plans.cancelRecordOffer)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
        .opaqueSheetBackground()
    }
}

// 設定の入口と利用プランの両方で、適用中のプランを示す
struct CurrentPlanBadge: View {
    let plan: RecordPlan
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        Text(plan.title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(colors.skyText)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(colors.skySelection, in: Capsule())
    }
}

struct RecordPlanSettings: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(RecordPlanStore.self) private var plans
    @Environment(\.modelContext) private var context
    // 記録は件数だけを数え、全件を読み込まない
    @State private var recordCount = 0
    @Query(filter: #Predicate<Product> { !$0.archived }) private var activeProducts: [Product]
    @Query(filter: #Predicate<Store> { !$0.archived }) private var activeStores: [Store]
    @State private var notice: String?
    @State private var downgradeChoice: RecordPlan?
    @State private var help: Help?

    private enum Anchor { case planOptions }

    private enum Help: Hashable {
        case limits, restore

        var title: LocalizedStringKey {
            switch self {
            case .limits: "件数と上限のヘルプ"
            case .restore: "購入の復元のヘルプ"
            }
        }

        var text: LocalizedStringResource {
            switch self {
            case .limits:
                """
                **商品数・店舗数・記録数**
                商品数と店舗数にはアーカイブ済みを含みません。記録数は全商品の合計です。記録の上限は商品ごとに適用され、保存期間の制限はありません。

                **記録が上限に達したとき**
                \(String(localized: rollingRecordExplanation))

                上限を超えてすでに保存されている記録は残ります。その商品に新しく記録を追加するには、記録を整理するか、上限の大きいプランを選んでください。
                """
            case .restore:
                """
                **購入を復元**
                機種変更や再インストールのあと、購入時と同じApple Accountを使って「購入を復元」をタップすると、購入済みのプレミアムを再び使えます。

                記録を移すには、設定の「バックアップを読み込む」を使ってください。
                """
            }
        }
    }


    var body: some View {
        ScrollViewReader { scroll in
            Form {
                Section {
                    if plans.plan == .plus {
                        currentPlanLabel
                    } else {
                        Button {
                            // 現在のプランをタップすると、同じ画面内の選択欄へ移動する
                            withAnimation(reduceMotion ? nil : .default) { scroll.scrollTo(Anchor.planOptions, anchor: .top) }
                        } label: {
                            currentPlanLabel.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("プランを変更")
                    }
                    LabeledContent {
                        countLabel(activeProducts.count, limit: plans.plan.catalogLimit)
                    } label: {
                        HStack(spacing: 7) {
                            Text("商品数")
                            panelHelpButton("件数と上限のヘルプ", largeTarget: true) { help = .limits }
                        }
                    }
                    LabeledContent("店舗数") {
                        countLabel(activeStoreCount, limit: plans.plan.catalogLimit)
                    }
                    LabeledContent("記録数") {
                        if plans.plan.recordLimitPerProduct != nil {
                            // 合計件数を商品ごとの上限と比較しない
                            Text("\(recordCount)件").monospacedDigit().foregroundStyle(Color.primary)
                        } else {
                            countLabel(recordCount, limit: nil)
                        }
                    }
                    if let limit = plans.plan.recordLimitPerProduct {
                        LabeledContent("商品ごとの記録上限") {
                            Text("\(limit)件").monospacedDigit().foregroundStyle(Color.primary)
                        }
                    }
                } footer: {
                    if plans.plan == .plus {
                        // 購入後も利用できる機能を読みやすい大きさで示す
                        Text(premiumBenefits)
                            .font(.footnote).foregroundStyle(Color.primary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if plans.plan != .plus {
                    planSelection
                }
                Section {
                    HStack(spacing: 7) {
                        // 復元とヘルプは別々に操作できるようにする
                        Button {
                            Task { notice = await plans.restore() }
                        } label: {
                            Label("購入を復元", systemImage: "arrow.clockwise")
                                .labelStyle(.titleAndIcon)
                                .font(.body.weight(.semibold))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .disabled(plans.isBusy || plans.isUsingDebugPlan)
                        panelHelpButton("購入の復元のヘルプ", largeTarget: true) { help = .restore }
                    }
                }
            }
            .listSectionSpacing(.custom(12))
        }
        .sokoneListBackground()
        .navigationTitle("利用プラン")
        .onAppear(perform: refreshRecordCount)
        .onReceive(NotificationCenter.default.publisher(for: CatalogChanges.didSave, object: context).receive(on: RunLoop.main)) { notification in
            if CatalogChanges.inNotification(notification).contains(.records) { refreshRecordCount() }
        }
        .navigationBarTitleDisplayMode(.inline)
        // 設定のシート内で説明を開き、戻ると利用プランを表示する
        .navigationDestination(item: $help) { topic in
            HelpTextPage(title: topic.title, text: topic.text)
        }
        .alert("利用プラン", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
        .confirmationDialog("件数の上限を下げますか？",
                            isPresented: Binding(get: { downgradeChoice != nil }, set: { if !$0 { downgradeChoice = nil } }),
                            titleVisibility: .visible, presenting: downgradeChoice) { choice in
            Button("広告なしに変更") { plans.chooseInSettings(choice) }
        } message: { _ in
            Text("既存の商品・店舗・記録は残ります。商品や店舗を追加する枠がないときは、先に別の商品や店舗をアーカイブしてください。記録の上限を超えている商品に記録を追加するには、その商品の記録を整理してください。")
        }
    }

    private var currentPlanLabel: some View {
        LabeledContent("現在のプラン") { CurrentPlanBadge(plan: plans.plan) }
            .font(.headline)
            .frame(minHeight: 44)
    }

    private var activeStoreCount: Int {
        // 店舗の固定候補は実際の登録件数から除く
        activeStores.lazy.filter { $0.id != Store.unknownID }.count
    }

    @ViewBuilder
    private func countLabel(_ count: Int, limit: Int?) -> some View {
        // 無制限のときは読み上げにも件数の単位を付ける
        if let limit {
            // 追加枠がないときは色と記号の両方で知らせる
            HStack(spacing: 5) {
                if limit <= count {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(limit < count ? Text("上限超過") : Text("上限に到達"))
                }
                Text("\(count) / \(limit)件")
                    .fontWeight(limit <= count ? .semibold : .regular)
                    .monospacedDigit().foregroundStyle(Color.primary)
            }
        } else {
            Text("\(count) / 無制限")
                .monospacedDigit().foregroundStyle(Color.primary)
                .accessibilityLabel(Text("\(count)件（件数制限なし）"))
        }
    }

    private var planSelection: some View {
        Section {
            planButton(.free)
                .id(Anchor.planOptions)
            planButton(.advertising)
            PlusPurchaseRow()
        } header: {
            CatalogHeading("プランを変更")
        }
    }

    @ViewBuilder
    private func planButton(_ option: RecordPlan) -> some View {
        if plans.plan == option {
            // 現在のプランはタップ不要の行として色と丸チェックで区別する
            PlanOption(title: option.title, detail: option.planAllowance, selected: true)
                .listRowBackground(SokonePalette(colorScheme: colorScheme).skyBackground)
        } else {
            Button {
                // プラン変更で既存件数が上限を超える場合は、追加条件を案内する
                if option == .free, let recordLimit = option.recordLimitPerProduct, let catalogLimit = option.catalogLimit,
                   catalogLimit < activeProducts.count || catalogLimit < activeStoreCount || hasProductOverRecordLimit(recordLimit) {
                    downgradeChoice = option
                } else {
                    plans.chooseInSettings(option)
                }
            } label: {
                PlanOption(title: option.title, detail: option.planAllowance)
            }
        }
    }

    private func refreshRecordCount() {
        recordCount = (try? context.fetchCount(FetchDescriptor<PriceRecord>())) ?? recordCount
    }

    private func hasProductOverRecordLimit(_ limit: Int) -> Bool {
        // 合計件数ではなく、商品ごとの件数でプラン変更時の案内を判断する
        // 判定はプランを選んだときだけ行うため、ここで記録を読む
        // 読めなかった場合は、確認を出す側に倒す
        guard let records = try? context.fetch(FetchDescriptor<PriceRecord>()) else { return true }
        var counts: [UUID: Int] = [:]
        return records.contains { record in
            counts[record.productID, default: 0] += 1
            return limit < counts[record.productID, default: 0]
        }
    }
}

private struct PlusPurchaseRow: View {
    @Environment(RecordPlanStore.self) private var plans
    @State private var notice: String?
    let isPlanChange: Bool

    init(isPlanChange: Bool = false) {
        self.isPlanChange = isPlanChange
    }

    private var detailColor: Color { isPlanChange ? .primary : .secondary }
    // 記録の上限シートでは、初回の取得前にもプラン変更の操作名を表示する
    private let planChangeTitle: LocalizedStringKey = "プレミアムプランに変更する"

    private var productLookupTitle: LocalizedStringKey {
        if plans.productLoadFailed { return "購入情報を再取得" }
        return isPlanChange ? planChangeTitle : "買い切りの価格を確認"
    }

    var body: some View {
        Group {
            if plans.isUsingDebugPlan {
                Button {
                    // デバッグ中は購入せずに、プレミアムの動作へ切り替える
                    plans.chooseInSettings(.plus)
                } label: {
                    PlanOption(title: isPlanChange ? planChangeTitle : RecordPlan.plus.title,
                               detail: premiumBenefits, detailColor: detailColor)
                }
            } else if let product = plans.product {
                Button {
                    Task { notice = await plans.purchase() }
                } label: {
                    if isPlanChange {
                        // 上限の案内では操作名をそろえ、買い切り価格は説明の先頭に出す
                        PlanOption(title: planChangeTitle,
                                   detail: "\(product.displayPrice)（買い切り）\n\(Text(premiumBenefits))",
                                   detailColor: detailColor)
                    } else {
                        PlanOption(title: "プレミアム \(product.displayPrice)（買い切り）", detail: premiumBenefits)
                    }
                }
            } else if plans.isLoadingProduct {
                ProgressView("購入情報を確認中")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    // 取得できなかったことを表示し、同じ場所から再試行できるようにする
                    if plans.productLoadFailed {
                        Text("購入情報を取得できませんでした")
                            .font(.footnote)
                            .foregroundStyle(detailColor)
                    }
                    Button(action: plans.loadProduct) {
                        PlanOption(title: productLookupTitle, detail: premiumBenefits, detailColor: detailColor)
                    }
                }
            }
        }
        .disabled(plans.isBusy && !plans.isUsingDebugPlan)
        .task(id: plans.isUsingDebugPlan) { plans.loadProduct() }
        .alert("プレミアム", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
    }
}

private struct PlanOption: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var detailColor: Color = .secondary
    var selected = false

    var body: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        // チェックを見出し行に置き、説明には横幅をすべて使う
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.headline)
                    .foregroundStyle(selected ? Color.primary : colors.skyText)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(colors.skyText)
                        .accessibilityHidden(true)
                }
            }
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(selected ? Color.primary : detailColor)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
