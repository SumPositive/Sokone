// 記録数が上限に達したときの案内と、設定のプラン選択

import StoreKit
import SwiftData
import SwiftUI

// 上限の案内と設定で、記録の入れ替えを同じ文言で説明する
private let rollingRecordExplanation: LocalizedStringKey =
    "上限に達したあとも、件数を増やさずに使い続けられます。新しい記録を保存するたびに、全商品の中で記録日が最も古い1件を削除します。"

extension RecordPlan {
    var title: LocalizedStringKey {
        switch self {
        case .free: "広告なし"
        case .advertising: "広告付き"
        case .plus: "Plus"
        }
    }

    var recordAllowance: LocalizedStringKey {
        if let limit { return "記録 \(limit)件" }
        return "過去3年分・件数制限なし"
    }
}

struct RecordLimitSheet: View {
    let offer: RecordPlanStore.Offer
    @Environment(RecordPlanStore.self) private var plans

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let limit = offer.plan.limit, limit < offer.count {
                        Text("価格記録が\(offer.count)件あります。現在の上限は\(limit)件です。既存の履歴はそのまま閲覧・書き出しできます。記録を追加するには、上限内まで整理するか、上限の大きいプランを選んでください。")
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("価格記録が\(offer.count)件になりました。")
                                .font(.headline)
                            Text(rollingRecordExplanation)
                        }
                    }
                }
                Section {
                    Button {
                        // 上限ちょうどの案内で続けると、以後は同じ案内を繰り返さない
                        plans.choose(offer.plan, confirmsRolling: offer.count == offer.plan.limit)
                        plans.offer = nil
                    } label: {
                        let overLimit = (offer.plan.limit ?? offer.count) < offer.count
                        switch offer.plan {
                        case .free:
                            PlanOption(title: overLimit ? "広告なしで整理する" : "広告なしで続ける",
                                       detail: offer.plan.recordAllowance, icon: "list.bullet")
                        case .advertising:
                            PlanOption(title: overLimit ? "広告付きで整理する" : "広告付きで続ける",
                                       detail: offer.plan.recordAllowance, icon: "rectangle.inset.filled")
                        case .plus:
                            EmptyView()
                        }
                    }
                    .disabled(!plans.canConfirmFreePlan)
                    if offer.plan == .free {
                        Button {
                            // バナーの読み込み結果にかかわらず、選択した時点で200件枠にする
                            plans.choose(.advertising)
                            plans.offer = nil
                        } label: {
                            PlanOption(title: "広告付きで続ける", detail: RecordPlan.advertising.recordAllowance,
                                       icon: "rectangle.inset.filled")
                        }
                        .disabled(!plans.canConfirmFreePlan)
                    }
                    PlusPurchaseRow()
                }
                if !plans.canConfirmFreePlan {
                    Section {
                        Button("購入状況を再確認") { Task { await plans.refreshEntitlement() } }
                            .disabled(plans.isCheckingPurchase)
                        Button("閉じる") { plans.offer = nil }
                    }
                }
            }
            .sokoneListBackground()
            .navigationTitle("記録の上限")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
        .opaqueSheetBackground()
    }
}

struct RecordPlanSettings: View {
    @Environment(RecordPlanStore.self) private var plans
    @Query private var records: [PriceRecord]
    @State private var notice: String?
    @State private var downgradeChoice: RecordPlan?

    var body: some View {
        Form {
            Section {
                LabeledContent("現在のプラン") { Text(plans.plan.title) }
                LabeledContent("価格記録") {
                    if let limit = plans.plan.limit {
                        Text("\(records.count) / \(limit)件")
                    } else {
                        Text("\(records.count)件（件数制限なし）")
                    }
                }
            } footer: {
                Text("件数は全商品の価格記録の合計です。保存期間は全プラン共通で、記録日から3年間です。")
            }
            if plans.plan != .plus {
                Section {
                    planButton(.free)
                    planButton(.advertising)
                    PlusPurchaseRow()
                } footer: {
                    if let limit = plans.plan.limit, limit < records.count {
                        Text("上限を超えている履歴はそのまま残ります。新しく保存するには、件数を整理するか、上限の大きいプランを選んでください。")
                    } else {
                        Text(rollingRecordExplanation)
                    }
                }
            }
            Section {
                Button("購入を復元") {
                    Task { notice = await plans.restore() }
                }
                .disabled(plans.isBusy)
            }
        }
        .sokoneListBackground()
        .navigationTitle("記録プラン")
        .navigationBarTitleDisplayMode(.inline)
        .alert("記録プラン", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
        .confirmationDialog("記録の上限を下げますか？",
                            isPresented: Binding(get: { downgradeChoice != nil }, set: { if !$0 { downgradeChoice = nil } }),
                            titleVisibility: .visible, presenting: downgradeChoice) { choice in
            Button("広告なしに変更") { plans.choose(choice) }
        } message: { _ in
            Text("既存の記録は保持します。新しい記録を保存するには、件数を整理するか、上限の大きいプランを選んでください。")
        }
    }

    private func planButton(_ option: RecordPlan) -> some View {
        Button {
            // 上限を下げる場合は、記録を保持することと追加条件を確認する
            if option == .free, let limit = option.limit, limit < records.count {
                downgradeChoice = option
            } else {
                plans.choose(option)
            }
        } label: {
            PlanOption(title: option.title, detail: option.recordAllowance,
                       icon: option.showsAds ? "rectangle.inset.filled" : "list.bullet", selected: plans.plan == option)
        }
        .disabled(plans.plan == option || !plans.canConfirmFreePlan)
    }
}

private struct PlusPurchaseRow: View {
    @Environment(RecordPlanStore.self) private var plans
    @State private var notice: String?

    var body: some View {
        Group {
            if let product = plans.product {
                Button {
                    Task { notice = await plans.purchase() }
                } label: {
                    PlanOption(title: "買い切りで利用する \(product.displayPrice)", detail: "広告なし・過去3年分の件数制限なし", icon: "star")
                }
            } else if plans.isBusy {
                ProgressView("購入情報を確認中")
            } else {
                Button {
                    Task {
                        await plans.loadProduct()
                        if plans.product == nil { notice = String(localized: "購入情報を取得できませんでした") }
                    }
                } label: {
                    PlanOption(title: "買い切りの価格を確認", detail: "広告なし・過去3年分の件数制限なし", icon: "star")
                }
            }
        }
        .disabled(plans.isBusy)
        .task { await plans.loadProduct() }
        .alert("Plus", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
    }
}

private struct PlanOption: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let icon: String
    var selected = false

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: selected ? "checkmark.circle.fill" : icon)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
