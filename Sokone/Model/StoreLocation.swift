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

    private static let maximumPlaces = 10

    private struct Place: Codable, Equatable {
        let latitude: Double
        let longitude: Double
        var days: Set<Int> = []
        var voteDays: Set<Int> = []

        var location: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }
        var lastDay: Int { days.max() ?? 0 }
    }

    @MainActor
    static func preferredStore(near location: CLLocation, in context: ModelContext,
                               including activeStoreIDs: Set<UUID>) throws -> UUID? {
        // 編集中の入力と位置情報の保存を別のコンテキストで扱う
        let locationContext = ModelContext(context.container)
        locationContext.autosaveEnabled = false
        let cutoff = expirationCutoff()
        try migrateLegacySamples(in: locationContext, cutoff: cutoff)

        var storesByDay: [Int: Set<UUID>] = [:]
        let cutoffDay = RecordDay.key(cutoff)
        let savedLocations = FetchDescriptor<Store>(predicate: #Predicate { $0.branchLocationData != nil && !$0.archived })
        let stores = try locationContext.fetch(savedLocations)
        for store in stores where activeStoreIDs.contains(store.id) {
            for place in recentPlaces(for: store, since: cutoffDay) where location.distance(from: place.location) <= radius {
                for day in place.voteDays {
                    storesByDay[day, default: []].insert(store.id)
                }
            }
        }

        // 固定候補の「未選択」は店舗マスターを持たないので、従来どおり記録を参照する
        let unknownID = Store.unknownID
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate {
            $0.storeID == unknownID && $0.storeLocationData != nil && cutoff <= $0.createdAt
        })
        let records = try locationContext.fetch(descriptor)
        for record in records {
            guard let sample = sample(for: record), sample.countsAsVote,
                  location.distance(from: sample.location) <= radius else { continue }
            storesByDay[RecordDay.key(record.createdAt), default: []].insert(unknownID)
        }
        return strongestStore(in: storesByDay)
    }

    static func strongestStore(in storesByDay: [Int: Set<UUID>]) -> UUID? {
        var selectionDays: [UUID: Int] = [:]
        var repeatedStores = 0
        var votes: [UUID: Int] = [:]
        for stores in storesByDay.values {
            // 複数の店舗を選んだ日も、除外判定では実店舗ごとに1日と数える
            for store in stores where store != Store.unknownID {
                selectionDays[store, default: 0] += 1
                if selectionDays[store] == 2 {
                    repeatedStores += 1
                    if 2 <= repeatedStores { return nil }
                }
            }
            // 候補を選ぶ票には、店舗が一つだけ選ばれた日を使う
            if stores.count == 1, let store = stores.first { votes[store, default: 0] += 1 }
        }
        return votes.first { 3 <= $0.value && storesByDay.count * 3 <= $0.value * 4 }?.key
    }

    @MainActor
    static func capture(recordID: UUID, storeID: UUID, countsAsVote: Bool, wasSuggested: Bool,
                        in container: ModelContainer) async {
        // 引き継いだ店舗名だけでは新しい支店として扱わない
        guard countsAsVote || wasSuggested,
              let location = await StoreLocationRequest.locate(asksPermission: false) else { return }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.id == recordID })
        guard let record = (try? context.fetch(descriptor))?.first, record.storeID == storeID else { return }

        if storeID == Store.unknownID {
            guard countsAsVote else { return }
            let sample = Sample(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                                countsAsVote: true)
            record.storeLocationData = try? JSONEncoder().encode(sample)
            try? context.save()
        } else {
            try? saveVisit(near: location, for: storeID, on: record.createdAt, countsAsVote: countsAsVote, in: context)
        }
    }

    // 同じ場所で一日に何件保存しても、利用日数は1日として数える
    @MainActor
    static func saveVisit(near location: CLLocation, for storeID: UUID, on date: Date, countsAsVote: Bool,
                          in context: ModelContext) throws {
        let cutoff = expirationCutoff()
        guard cutoff <= date else { return }
        try migrateLegacySamples(in: context, cutoff: cutoff)
        let descriptor = FetchDescriptor<Store>(predicate: #Predicate { $0.id == storeID && !$0.archived })
        guard let store = try context.fetch(descriptor).first else { return }
        var places = recentPlaces(for: store, since: RecordDay.key(cutoff))
        let coordinate = location.coordinate
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }

        let index: Int
        if let nearby = nearestPlace(to: location, in: places) {
            index = nearby
        } else {
            // 自動選択時の測位が既知の場所から外れた場合は、新しい支店を登録しない
            guard countsAsVote else { return }
            if maximumPlaces <= places.count, let leastUsed = places.indices.min(by: {
                retentionPriority(places[$0]) < retentionPriority(places[$1])
            }) {
                places.remove(at: leastUsed)
            }
            places.append(Place(latitude: coordinate.latitude, longitude: coordinate.longitude))
            index = places.count - 1
        }

        let day = RecordDay.key(date)
        places[index].days.insert(day)
        if countsAsVote { places[index].voteDays.insert(day) }
        try context.performCatalogMutation([]) { mutation in
            mutation.preserve(store, \.branchLocationData)
            try save(places, on: store)
        }
    }

    // 旧版の価格記録にある位置を取り込み、移行と旧座標の削除を一度に保存する
    @MainActor
    private static func migrateLegacySamples(in context: ModelContext, cutoff: Date) throws {
        let unknownID = Store.unknownID
        let descriptor = FetchDescriptor<PriceRecord>(predicate: #Predicate {
            $0.storeID != unknownID && $0.storeLocationData != nil
        }, sortBy: [SortDescriptor(\PriceRecord.createdAt)])
        let records = try context.fetch(descriptor)
        guard !records.isEmpty else { return }
        let stores = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<Store>()).map { ($0.id, $0) })
        let cutoffDay = RecordDay.key(cutoff)

        try context.performCatalogMutation([]) { mutation in
            for (id, visits) in Dictionary(grouping: records, by: \.storeID) {
                if let store = stores[id] {
                    var places = recentPlaces(for: store, since: cutoffDay)
                    for record in visits where cutoff <= record.createdAt {
                        guard let sample = sample(for: record), sample.countsAsVote else { continue }
                        let index = nearestPlace(to: sample.location, in: places) ?? places.count
                        if index == places.count {
                            places.append(Place(latitude: sample.latitude, longitude: sample.longitude))
                        }
                        let day = RecordDay.key(record.createdAt)
                        places[index].days.insert(day)
                        places[index].voteDays.insert(day)
                    }
                    let retained = places.sorted { retentionPriority($1) < retentionPriority($0) }.prefix(maximumPlaces)
                    mutation.preserve(store, \.branchLocationData)
                    try save(Array(retained), on: store)
                }
                for record in visits {
                    mutation.preserve(record, \.storeLocationData)
                    record.storeLocationData = nil
                }
            }
        }
    }

    // 保存日が古い位置情報だけを消し、価格記録は保持する
    @MainActor
    static func removeExpiredSamples(in container: ModelContainer) throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let cutoff = expirationCutoff()
        try migrateLegacySamples(in: context, cutoff: cutoff)
        let records = FetchDescriptor<PriceRecord>(predicate: #Predicate {
            $0.storeLocationData != nil && $0.createdAt < cutoff
        })
        let stores = FetchDescriptor<Store>(predicate: #Predicate { $0.branchLocationData != nil })
        for record in try context.fetch(records) { record.storeLocationData = nil }
        let cutoffDay = RecordDay.key(cutoff)
        for store in try context.fetch(stores) {
            let recent = recentPlaces(for: store, since: cutoffDay)
            if recent != places(for: store) || recent.isEmpty { try save(recent, on: store) }
        }
        if context.hasChanges { try context.save() }
    }

    private static func sample(for record: PriceRecord) -> Sample? {
        guard let data = record.storeLocationData,
              let sample = try? JSONDecoder().decode(Sample.self, from: data),
              CLLocationCoordinate2DIsValid(sample.location.coordinate) else { return nil }
        return sample
    }

    private static func places(for store: Store) -> [Place] {
        guard let data = store.branchLocationData else { return [] }
        return (try? JSONDecoder().decode([Place].self, from: data)) ?? []
    }

    private static func recentPlaces(for store: Store, since cutoff: Int) -> [Place] {
        places(for: store).compactMap { place in
            var place = place
            place.days = place.days.filter { cutoff <= $0 }
            place.voteDays.formIntersection(place.days)
            return place.days.isEmpty ? nil : place
        }
    }

    private static func nearestPlace(to location: CLLocation, in places: [Place]) -> Int? {
        places.enumerated().lazy.map { ($0.offset, location.distance(from: $0.element.location)) }
            .filter { $0.1 <= radius }.min { $0.1 < $1.1 }?.0
    }

    private static func retentionPriority(_ place: Place) -> (Int, Int) {
        // 利用日数が同じときは、最後に使った日が古い場所から入れ替える
        (place.days.count, place.lastDay)
    }

    private static func save(_ places: [Place], on store: Store) throws {
        store.branchLocationData = places.isEmpty ? nil : try JSONEncoder().encode(places)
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
