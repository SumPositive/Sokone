// 記録プランの選択と、App Storeで検証済みの買い切り購入を管理する

import Foundation
import Observation
import StoreKit
import SwiftData

@MainActor
@Observable
final class RecordPlanStore {
    struct Offer: Identifiable {
        let id = UUID()
        let plan: RecordPlan
        let productID: UUID
        let productName: String
        let count: Int
    }

    private enum Entitlement { case checking, none, plus, unverified }

    static let productID = "com.azukid.sokone.plus"
    // 商品別の入れ替えについて、旧上限での確認とは分けて記録する
    private static let acknowledgementKey = "recordPlan.confirmedProductRolling"
    private let defaults: UserDefaults
    private let usesStoreKit: Bool
    private var entitlement: Entitlement
    private var freePlan: RecordPlan
    private var acknowledgedPlans: Set<String>
    private var refreshGeneration = 0

    private(set) var product: StoreKit.Product?
    private(set) var isBusy = false
    var offer: Offer?
    @ObservationIgnored private var pendingRecordStart: (() -> Void)?

    init(defaults: UserDefaults = .standard, usesStoreKit: Bool = true) {
        self.defaults = defaults
        self.usesStoreKit = usesStoreKit
        entitlement = usesStoreKit ? .checking : .none
        let storedPlan = defaults.string(forKey: "recordPlan.freeChoice")
        freePlan = storedPlan == RecordPlan.advertising.rawValue ? .advertising : .free
        acknowledgedPlans = Set(defaults.stringArray(forKey: Self.acknowledgementKey) ?? [])
        #if DEBUG
        debugPlan = defaults.string(forKey: Self.debugPlanKey).flatMap(RecordPlan.init(rawValue:))
        debugAcknowledgedPlans = Set(defaults.stringArray(forKey: Self.debugAcknowledgementKey) ?? [])
        #endif
    }

    #if DEBUG
    private static let debugPlanKey = "recordPlan.debugPreview"
    private static let debugAcknowledgementKey = "recordPlan.debugConfirmedProductRolling"
    private var debugAcknowledgedPlans: Set<String>

    // デバッグの選択と入れ替えの同意を、実際のプランの設定と分けて保存する
    var debugPlan: RecordPlan? {
        didSet {
            defaults.set(debugPlan?.rawValue, forKey: Self.debugPlanKey)
            if oldValue != debugPlan { offer = nil }
        }
    }
    #endif

    var plan: RecordPlan {
        #if DEBUG
        if let debugPlan { return debugPlan }
        #endif
        return entitlement == .plus ? .plus : freePlan
    }

    var photoLimit: Int { plan.photoLimit }

    var isUsingDebugPlan: Bool {
        #if DEBUG
        return debugPlan != nil
        #else
        return false
        #endif
    }

    private var activeAcknowledgements: Set<String> {
        #if DEBUG
        if isUsingDebugPlan { return debugAcknowledgedPlans }
        #endif
        return acknowledgedPlans
    }

    var showsAds: Bool { canConfirmFreePlan && plan.showsAds }
    var canReplaceOldest: Bool { canConfirmFreePlan && activeAcknowledgements.contains(plan.rawValue) }
    var canConfirmFreePlan: Bool { isUsingDebugPlan ? plan != .plus : entitlement == .none }
    var isCheckingPurchase: Bool { entitlement == .checking && !isUsingDebugPlan }

    func chooseInSettings(_ choice: RecordPlan) {
        #if DEBUG
        if isUsingDebugPlan {
            debugPlan = choice
            return
        }
        #endif
        // 購入情報の確認中でも無料プランの希望を保存でき、購入済みならプレミアムを優先する
        guard choice != .plus, entitlement != .plus else { return }
        saveFreePlan(choice)
    }

    func choose(_ choice: RecordPlan, confirmsRolling: Bool = false) {
        guard choice != .plus, canConfirmFreePlan else { return }
        #if DEBUG
        if isUsingDebugPlan {
            debugPlan = choice
            if confirmsRolling {
                debugAcknowledgedPlans.insert(choice.rawValue)
                defaults.set(Array(debugAcknowledgedPlans), forKey: Self.debugAcknowledgementKey)
            }
            return
        }
        #endif
        saveFreePlan(choice)
        if confirmsRolling {
            acknowledgedPlans.insert(choice.rawValue)
            defaults.set(Array(acknowledgedPlans), forKey: Self.acknowledgementKey)
        }
    }

    private func saveFreePlan(_ choice: RecordPlan) {
        freePlan = choice
        defaults.set(choice.rawValue, forKey: "recordPlan.freeChoice")
    }

    var hasPendingRecordStart: Bool { pendingRecordStart != nil }

    func requestRecordStart(for product: Product, in context: ModelContext,
                            onReady: @escaping () -> Void, onFailure: @escaping () -> Void) {
        do {
            _ = try context.requiresPriceRecordReplacement(for: product.id, plan: plan, canReplaceOldest: canReplaceOldest)
            onReady()
        } catch RecordCapacityError.needsChoice(let count), RecordCapacityError.alreadyOverLimit(let count) {
            // プラン選択や圧縮後に再確認し、入力できる状態になってから画面を開く
            pendingRecordStart = { [weak self] in
                self?.requestRecordStart(for: product, in: context, onReady: onReady, onFailure: onFailure)
            }
            needsChoice(count: count, product: product)
        } catch {
            onFailure()
        }
    }

    func resumePendingRecordStart() {
        let resume = pendingRecordStart
        pendingRecordStart = nil
        resume?()
    }

    func cancelRecordOffer() {
        pendingRecordStart = nil
        offer = nil
    }

    func needsChoice(count: Int, product: Product) {
        if plan != .plus {
            offer = Offer(plan: plan, productID: product.id, productName: product.name, count: count)
        }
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
        if plan == .plus { offer = nil }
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
        guard product == nil, usesStoreKit, !isBusy, !isUsingDebugPlan else { return }
        isBusy = true
        defer { isBusy = false }
        product = try? await StoreKit.Product.products(for: [Self.productID]).first
    }

    func purchase() async -> String? {
        guard let product, !isBusy, !isUsingDebugPlan else { return nil }
        isBusy = true
        defer { isBusy = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)) where transaction.productID == Self.productID && transaction.revocationDate == nil:
                // 購入が確認できた時点で広告を止め、上限を解除する
                refreshGeneration += 1
                entitlement = .plus
                if plan == .plus { offer = nil }
                await transaction.finish()
                return nil
            case .success:
                return String(localized: "購入を確認できませんでした。設定の「購入を復元」から確認できます")
            case .pending:
                return String(localized: "購入は承認待ちです。承認されると「プレミアム」が有効になります")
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
        guard usesStoreKit, !isBusy, !isUsingDebugPlan else { return nil }
        isBusy = true
        defer { isBusy = false }
        do {
            // 認証が必要なため、設定のボタンを押された時だけ強制同期する
            try await AppStore.sync()
            await refreshEntitlement()
            if entitlement == .plus { return String(localized: "プレミアムを復元しました") }
            if entitlement == .unverified { return String(localized: "購入を確認できませんでした") }
            return String(localized: "復元できる「プレミアム」の購入が見つかりませんでした")
        } catch {
            return String(localized: "購入を復元できませんでした。時間をおいてお試しください")
        }
    }
}
