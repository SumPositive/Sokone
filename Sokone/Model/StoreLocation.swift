import CoreLocation
import Foundation
import SwiftData

/// 新しい記録の店舗候補を推定するための、端末内だけの保存位置
enum StoreLocationHistory {
    private static let radius: CLLocationDistance = 100
    private static let retentionDays = 90

    private struct Sample: Codable {
        let latitude: Double
        let longitude: Double
        let countsAsVote: Bool

        var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
    }

    @MainActor
    static func preferredStore(near location: CLLocation, in context: ModelContext,
                               including activeStoreIDs: Set<UUID>) -> UUID? {
        let cutoff = expirationCutoff()
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate {
            $0.storeLocationData != nil && cutoff <= $0.createdAt
        })
        guard let records = try? context.fetch(descriptor) else { return nil }
        var storesByDay: [Int: Set<UUID>] = [:]
        for record in records where record.storeID == Store.unknownID || activeStoreIDs.contains(record.storeID) {
            guard let data = record.storeLocationData, let sample = try? JSONDecoder().decode(Sample.self, from: data),
                  sample.countsAsVote, location.distance(from: sample.location) <= radius else { continue }
            // 買い物をまとめて記録しても、実際の保存日ごとに1票だけ数える
            storesByDay[RecordDay.key(record.createdAt), default: []].insert(record.storeID)
        }
        return strongestStore(in: storesByDay)
    }

    static func strongestStore(in storesByDay: [Int: Set<UUID>]) -> UUID? {
        // 複数の店が選ばれた日は、どの店にも票を入れず全体の日数には含める
        var votes: [UUID: Int] = [:]
        for stores in storesByDay.values where stores.count == 1 {
            if let store = stores.first { votes[store, default: 0] += 1 }
        }
        return votes.first { 3 <= $0.value && storesByDay.count * 3 <= $0.value * 4 }?.key
    }

    @MainActor
    static func capture(recordID: UUID, storeID: UUID, countsAsVote: Bool, in container: ModelContainer) async {
        // 価格の保存を先に完了させ、iOSで許可済みの場合だけ位置を記録する
        guard let location = await StoreLocationRequest.locate(asksPermission: false) else { return }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.id == recordID })
        guard let record = (try? context.fetch(descriptor))?.first, record.storeID == storeID else { return }
        let coordinate = location.coordinate
        let sample = Sample(latitude: coordinate.latitude, longitude: coordinate.longitude, countsAsVote: countsAsVote)
        guard let data = try? JSONEncoder().encode(sample) else { return }
        record.storeLocationData = data
        try? context.save()
    }

    // 保存日が古い座標だけを定期的に消し、価格記録は保持する
    static func removeExpiredSamples(in container: ModelContainer) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let cutoff = expirationCutoff()
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate {
            $0.storeLocationData != nil && $0.createdAt < cutoff
        })
        for record in try context.fetch(descriptor) { record.storeLocationData = nil }
        try context.save()
    }

    private static func expirationCutoff() -> Date {
        RecordDay.date(RecordDay.offset(RecordDay.key(.now), by: 1 - retentionDays))
    }
}

/// 画面を開いた時と保存時だけ測位し、応答が遅いときは既定の店舗選択に進める
@MainActor
final class StoreLocationRequest: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation?, Never>?
    private var timeout: Task<Void, Never>?
    private var requestedFix = false

    static func locate(asksPermission: Bool) async -> CLLocation? {
        await StoreLocationRequest().locate(asksPermission: asksPermission)
    }

    private func locate(asksPermission: Bool) async -> CLLocation? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, asksPermission || manager.authorizationStatus != .notDetermined else {
                    continuation.resume(returning: nil)
                    return
                }
                self.continuation = continuation
                // 近接する店舗の候補を絞るため、10m程度の精度を一度だけ求める
                manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
                manager.delegate = self
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    self?.finish(nil)
                }
                if manager.authorizationStatus == .notDetermined {
                    manager.requestWhenInUseAuthorization()
                } else {
                    requestFixIfAuthorized()
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(nil) }
        }
    }

    private func requestFixIfAuthorized() {
        guard continuation != nil, !requestedFix else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            requestedFix = true
            manager.requestLocation()
        case .notDetermined:
            break
        default:
            finish(nil)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.requestFixIfAuthorized() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 古い測位、誤差の大きい測位、移動中の測位は店舗の推定に使わない
        let location = locations.last {
            CLLocationCoordinate2DIsValid($0.coordinate)
                && abs($0.timestamp.timeIntervalSinceNow) <= 15
                && (0...kCLLocationAccuracyHundredMeters).contains($0.horizontalAccuracy)
                && $0.speed <= 3
        }
        Task { @MainActor in self.finish(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }

    private func finish(_ location: CLLocation?) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        manager.stopUpdatingLocation()
        manager.delegate = nil
        continuation.resume(returning: location)
    }
}
