// 記録プランの選択と、App Storeで検証済みの買い切り購入を管理する

import Foundation
import Observation
import StoreKit

@MainActor
@Observable
final class RecordPlanStore {
    struct Offer: Identifiable {
        let id = UUID()
        let plan: RecordPlan
        let count: Int
    }

    private enum Entitlement { case checking, none, plus, unverified }

    static let productID = "com.azukid.sokone.plus"
    private let defaults: UserDefaults
    private let usesStoreKit: Bool
    private var entitlement: Entitlement
    private var freePlan: RecordPlan
    private var acknowledgedPlans: Set<String>
    private var refreshGeneration = 0

    private(set) var product: StoreKit.Product?
    private(set) var isBusy = false
    var offer: Offer?

    init(defaults: UserDefaults = .standard, usesStoreKit: Bool = true) {
        self.defaults = defaults
        self.usesStoreKit = usesStoreKit
        entitlement = usesStoreKit ? .checking : .none
        let storedPlan = defaults.string(forKey: "recordPlan.freeChoice")
        freePlan = storedPlan == RecordPlan.advertising.rawValue ? .advertising : .free
        acknowledgedPlans = Set(defaults.stringArray(forKey: "recordPlan.confirmedRolling") ?? [])
    }

    var plan: RecordPlan { entitlement == .plus ? .plus : freePlan }
    var showsAds: Bool { entitlement == .none && plan.showsAds }
    var canReplaceOldest: Bool {
        entitlement == .none && acknowledgedPlans.contains(plan.rawValue)
    }
    var canConfirmFreePlan: Bool { entitlement == .none }
    var isCheckingPurchase: Bool { entitlement == .checking }

    // 選択したプランだけを端末に保持し、Plusは毎回StoreKitの取引から判定する
    func choose(_ choice: RecordPlan, confirmsRolling: Bool = false) {
        guard choice != .plus, canConfirmFreePlan else { return }
        freePlan = choice
        defaults.set(choice.rawValue, forKey: "recordPlan.freeChoice")
        if confirmsRolling {
            acknowledgedPlans.insert(choice.rawValue)
            defaults.set(Array(acknowledgedPlans), forKey: "recordPlan.confirmedRolling")
        }
    }

    func reachedLimit(count: Int) {
        guard let limit = plan.limit, count == limit, !acknowledgedPlans.contains(plan.rawValue) else { return }
        offer = Offer(plan: plan, count: count)
    }

    func needsChoice(count: Int) {
        if plan != .plus { offer = Offer(plan: plan, count: count) }
    }

    func refreshEntitlement() async {
        guard usesStoreKit else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        var status: Entitlement = .none
        for await result in Transaction.currentEntitlements {
            switch result {
            case .verified(let transaction) where transaction.productID == Self.productID && transaction.revocationDate == nil:
                status = .plus
            case .unverified(let transaction, _) where transaction.productID == Self.productID && status != .plus:
                status = .unverified
            default:
                break
            }
            if status == .plus { break }
        }
        guard !Task.isCancelled, generation == refreshGeneration else { return }
        entitlement = status
        if status == .plus { offer = nil }
    }

    func observePurchases() async {
        guard usesStoreKit else { return }
        // 承認待ちの購入や他の端末での変更も受け取る
        for await result in Transaction.updates {
            guard !Task.isCancelled else { return }
            switch result {
            case .verified(let transaction) where transaction.productID == Self.productID:
                await refreshEntitlement()
                await transaction.finish()
            case .unverified(let transaction, _) where transaction.productID == Self.productID:
                await refreshEntitlement()
            default:
                continue
            }
        }
    }

    func loadProduct() async {
        guard product == nil, usesStoreKit, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        product = try? await StoreKit.Product.products(for: [Self.productID]).first
    }

    func purchase() async -> String? {
        guard let product, !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)) where transaction.productID == Self.productID && transaction.revocationDate == nil:
                // 購入が確認できた時点で広告を止め、上限を解除する
                refreshGeneration += 1
                entitlement = .plus
                offer = nil
                await transaction.finish()
                return nil
            case .success:
                return String(localized: "購入を確認できませんでした。設定の「購入を復元」から確認できます")
            case .pending:
                return String(localized: "購入は承認待ちです。承認されるとPlusが有効になります")
            case .userCancelled:
                return nil
            @unknown default:
                return String(localized: "購入を確認できませんでした")
            }
        } catch {
            return String(localized: "購入できませんでした。時間をおいてお試しください")
        }
    }

    func restore() async -> String? {
        guard usesStoreKit, !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        do {
            // 認証が必要なため、設定のボタンを押された時だけ強制同期する
            try await AppStore.sync()
            await refreshEntitlement()
            if entitlement == .plus { return String(localized: "Plusを復元しました") }
            if entitlement == .unverified { return String(localized: "購入を確認できませんでした") }
            return String(localized: "復元できるPlusの購入が見つかりませんでした")
        } catch {
            return String(localized: "購入を復元できませんでした。時間をおいてお試しください")
        }
    }
}
