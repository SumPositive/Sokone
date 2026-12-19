// 記録の写真を選択・撮影し、iOSの写真ライブラリから表示する

import AVFoundation
import os
import Photos
import PhotosUI
import SwiftUI
import UIKit

enum RecordPhotoLibrary {
    static var hasReadAccess: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    static func saveCapture(_ image: UIImage) async throws -> RecordPhotoReference {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CaptureError.noAccess }

        // 写真ライブラリへの書き込みが完了してから、参照を記録に渡す
        let identifier = OSAllocatedUnfairLock(initialState: String?.none)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetChangeRequest.creationRequestForAsset(from: image)
            identifier.withLock { $0 = request.placeholderForCreatedAsset?.localIdentifier }
        }
        guard let id = identifier.withLock({ $0 }) else { throw CaptureError.missingReference }
        return RecordPhotoReference(localIdentifier: id)
    }

    static func cloudIdentifiers(for localIDs: [String]) -> [String: Data] {
        // 許可済みの写真だけ、バックアップの書き出し時にまとめて識別子を取得する
        guard hasReadAccess, !localIDs.isEmpty else { return [:] }
        return PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: localIDs)
            .compactMapValues { result in
                guard let identifier = try? result.get() else { return nil }
                return try? NSKeyedArchiver.archivedData(withRootObject: identifier, requiringSecureCoding: true)
            }
    }

    static func image(for reference: RecordPhotoReference, pixelSize: CGFloat = 1600) async -> UIImage? {
        guard hasReadAccess else { return nil }
        let asset = await Task.detached { findAsset(for: reference) }.value
        guard let asset, !Task.isCancelled else { return nil }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        // 元の写真がiCloudにだけある場合も、プランにかかわらず表示する
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            // 中間画像を除き、完了・エラー・キャンセルのいずれかで一度だけ再開する
            let finished = OSAllocatedUnfairLock(initialState: false)
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: pixelSize, height: pixelSize), contentMode: .aspectFit, options: options
            ) { image, info in
                let failed = info?[PHImageErrorKey] != nil || info?[PHImageCancelledKey] as? Bool == true
                guard failed || info?[PHImageResultIsDegradedKey] as? Bool != true else { return }
                let alreadyFinished = finished.withLock { value in
                    let previous = value
                    value = true
                    return previous
                }
                if !alreadyFinished { continuation.resume(returning: failed ? nil : image) }
            }
        }
    }

    private static func findAsset(for reference: RecordPhotoReference) -> PHAsset? {
        if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [reference.localIdentifier], options: nil).firstObject {
            return asset.mediaType == .image ? asset : nil
        }
        // 機種変更時は、クラウドの識別子から端末内の写真を引き直す
        guard let data = reference.cloudIdentifier,
              let identifier = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHCloudIdentifier.self, from: data)
        else { return nil }
        let library = PHPhotoLibrary.shared()
        let matches: [PHCloudIdentifier: Result<String, Error>]
        if #available(iOS 27, *) {
            matches = library.localIdentifierMappings(forSynced: [identifier])
        } else {
            matches = library.localIdentifierMappings(for: [identifier])
        }
        guard let result = matches[identifier], let localID = try? result.get(),
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil).firstObject,
              asset.mediaType == .image else { return nil }
        return asset
    }

    enum CaptureError: LocalizedError {
        case noAccess, missingReference

        var errorDescription: String? {
            switch self {
            case .noAccess:
                String(localized: "iOSの設定で、底値メモの写真への追加を許可してください。")
            case .missingReference:
                String(localized: "撮影した写真の参照を取得できませんでした。")
            }
        }
    }
}

struct RecordPhotoRow: View {
    @Binding var references: [RecordPhotoReference]
    @Binding var isSaving: Bool
    @Environment(RecordPlanStore.self) private var plans
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingHelp = false
    @State private var previewStart: RecordPhotoReference?
    @State private var showingPicker = false
    @State private var showingCamera = false
    @State private var selection: [PhotosPickerItem] = []
    @State private var recentCaptures: [String: UIImage] = [:]
    @State private var refreshCount = 0
    @State private var error: String?
    @State private var needsSettings = false

    private var availableSlots: Int { max(0, plans.photoLimit - references.count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("写真").font(.body.weight(.medium))
                Button { showingHelp = true } label: {
                    Image(systemName: "questionmark.circle")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("写真のヘルプ")
                Spacer(minLength: 4)
                if isSaving {
                    ProgressView().accessibilityLabel("写真を保存中")
                } else if !references.isEmpty {
                    // 復元やプラン変更で上限を超えているときは、枚数だけを表示する
                    Group {
                        if plans.photoLimit < references.count {
                            Text("\(references.count)枚")
                        } else {
                            Text("\(references.count) / \(plans.photoLimit)枚")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                photoMenu
            }
            if !references.isEmpty {
                // 枠に収まらないサムネイルも横にスクロールして確認できる
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(references) { reference in
                            RecordPhotoThumbnail(reference: reference, capturedImage: recentCaptures[reference.id],
                                                 refreshCount: refreshCount,
                                                 open: { previewStart = reference })
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .padding(.bottom, 6)
            }
        }
        .photosPicker(isPresented: $showingPicker, selection: $selection, maxSelectionCount: max(1, availableSlots),
                      selectionBehavior: .ordered, matching: .images, photoLibrary: .shared())
        .onChange(of: selection) { _, items in
            if !items.isEmpty { attachSelection(items) }
        }
        .sheet(isPresented: $showingHelp) {
            HelpTextSheet(title: "写真のヘルプ", text: """
                **写真を添付する**
                撮影した写真はiOSの「写真」アプリに保存されます。「写真から選ぶ」では、保存済みの写真を選べます。1件の記録に通常は1枚、プレミアムでは最大5枚添付できます。

                **写真を表示・取り外す**
                サムネイルをタップして写真を開き、ピンチやダブルタップで拡大・縮小できます。複数の写真はスワイプや下の矢印、ドットで切り替えます。記録の編集中は、写真シート右上の「解除」で、表示中の写真の添付を外せます。「写真」アプリから元の写真を削除すると、記録から表示できなくなります。表示には対象の写真へのアクセス許可が必要です。

                **iCloud写真とバックアップ**
                バックアップを新しい端末で読み込んだあとも、同じiCloudアカウントの「iCloud写真」に元の写真があれば表示できます。底値メモとバックアップには参照だけを保存します。
                """)
        }
        .sheet(item: $previewStart) { start in
            RecordPhotoGallery(references: references, firstID: start.id, recentCaptures: recentCaptures, onRemove: remove)
                .opaqueSheetBackground()
        }
        .fullScreenCover(isPresented: $showingCamera) {
            RecordPhotoCamera { image in
                showingCamera = false
                if let image { saveCapture(image) }
            }
            .ignoresSafeArea()
        }
        .alert("写真を追加できませんでした", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            if needsSettings { Button("設定を開く", action: openSettings) }
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: error ?? "")
        }
        .onChange(of: references.map(\.id)) { _, ids in
            // グラフの詳細から添付を外した場合も、メモリ上の撮影画像を手放す
            let retained = Set(ids)
            recentCaptures = recentCaptures.filter { retained.contains($0.key) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, !references.isEmpty { refreshCount += 1 }
        }
    }

    private var photoMenu: some View {
        Menu {
            Button("撮影", systemImage: "camera", action: openCamera)
            Button("写真から選ぶ", systemImage: "photo.on.rectangle") { showingPicker = true }
        } label: {
            // 商品一覧と同じ塗りつぶしの追加ボタンを使う
            Label("写真を追加", systemImage: "plus.circle.fill")
                .labelStyle(.iconOnly)
                .font(.title2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(isSaving || availableSlots == 0)
    }

    private func attachSelection(_ items: [PhotosPickerItem]) {
        selection = []
        needsSettings = false
        guard 0 < availableSlots else { return }
        var attached = Set(references.map(\.id))
        // 同じ写真は重複させず、空き枠まで選択順に追加する
        let newPhotos = items.compactMap { item -> RecordPhotoReference? in
            guard let id = item.itemIdentifier, attached.insert(id).inserted else { return nil }
            return RecordPhotoReference(localIdentifier: id)
        }
        references.append(contentsOf: newPhotos.prefix(availableSlots))
        if items.contains(where: { $0.itemIdentifier == nil }) {
            error = String(localized: "選んだ写真の一部を添付できませんでした。")
        }
        if !newPhotos.isEmpty, PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            Task {
                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                refreshCount += 1
            }
        }
    }

    private func remove(_ reference: RecordPhotoReference) {
        // 写真ライブラリからは消さず、記録との紐づけだけを外す
        references.removeAll { $0.id == reference.id }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private func openCamera() {
        needsSettings = false
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            error = String(localized: "この端末では撮影できません。「写真から選ぶ」をお使いください。")
            return
        }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                needsSettings = true
                error = String(localized: "iOSの設定で、底値メモのカメラへのアクセスを許可してください。")
                return
            }
            if 0 < availableSlots { showingCamera = true }
        }
    }

    private func saveCapture(_ image: UIImage) {
        guard 0 < availableSlots else { return }
        isSaving = true
        needsSettings = false
        Task {
            defer { isSaving = false }
            do {
                let saved = try await RecordPhotoLibrary.saveCapture(image)
                // 読み取り権限がなくても撮影直後はメモリ上の画像で確認できる
                if 0 < availableSlots {
                    recentCaptures[saved.id] = image.preparingThumbnail(of: CGSize(width: 1600, height: 1600)) ?? image
                    references.append(saved)
                }
            } catch {
                needsSettings = error as? RecordPhotoLibrary.CaptureError == .noAccess
                self.error = error.localizedDescription
            }
        }
    }
}

private struct RecordPhotoThumbnail: View {
    let reference: RecordPhotoReference
    let capturedImage: UIImage?
    let refreshCount: Int
    let open: () -> Void
    @State private var image: UIImage?

    private struct Request: Equatable {
        let reference: RecordPhotoReference
        let refreshCount: Int
    }

    var body: some View {
        Button(action: open) {
            Group {
                if let displayed = image ?? capturedImage {
                    Image(uiImage: displayed).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .tertiarySystemFill))
                }
            }
            .frame(width: 78, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("添付した写真を表示")
        .task(id: Request(reference: reference, refreshCount: refreshCount)) {
            let result = await RecordPhotoLibrary.image(for: reference, pixelSize: 240)
            if !Task.isCancelled { image = result }
        }
    }
}

// 編集操作と独立したボタンを、添付のある記録だけに置く
struct RecordPhotoAccessoryRow<Content: View>: View {
    let references: [RecordPhotoReference]
    let onRemove: ((RecordPhotoReference) -> Void)?
    @ViewBuilder let content: () -> Content

    init(record: PriceRecord, @ViewBuilder content: @escaping () -> Content) {
        // 保存済みの記録から開く写真は閲覧専用にする
        self.init(references: record.photoReferences, content: content)
    }

    init(references: [RecordPhotoReference], onRemove: ((RecordPhotoReference) -> Void)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.references = references
        self.onRemove = onRemove
        self.content = content
    }

    var body: some View {
        if !references.isEmpty {
            HStack(spacing: 4) {
                content().frame(maxWidth: .infinity, alignment: .leading)
                RecordPhotoButton(references: references, onRemove: onRemove)
            }
        } else {
            content()
        }
    }
}

struct RecordPhotoButton: View {
    static let hitWidth: CGFloat = 44
    let references: [RecordPhotoReference]
    let onRemove: ((RecordPhotoReference) -> Void)?
    let height: CGFloat
    let alignment: Alignment
    let leadingInset: CGFloat
    @State private var showingPhoto = false

    init(record: PriceRecord, height: CGFloat = 44, alignment: Alignment = .trailing, leadingInset: CGFloat = 0) {
        self.init(references: record.photoReferences, onRemove: nil, height: height, alignment: alignment,
                  leadingInset: leadingInset)
    }

    fileprivate init(references: [RecordPhotoReference], onRemove: ((RecordPhotoReference) -> Void)?,
                     height: CGFloat = 44, alignment: Alignment = .center, leadingInset: CGFloat = 0) {
        self.references = references
        self.onRemove = onRemove
        self.height = height
        self.alignment = alignment
        self.leadingInset = leadingInset
    }

    var body: some View {
        Button { showingPhoto = true } label: {
            Label("添付した写真を表示", systemImage: "photo")
                .labelStyle(.iconOnly)
                // タップ領域を保ったまま、アイコンを金額の近くに置けるようにする
                .padding(.leading, leadingInset)
                .frame(width: Self.hitWidth, height: height, alignment: alignment)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .sheet(isPresented: $showingPhoto) {
            // 一覧の描画時には読み込まず、シートで選んだ写真を表示する
            RecordPhotoGallery(references: references, onRemove: onRemove).opaqueSheetBackground()
        }
    }
}

private struct RecordPhotoGallery: View {
    let recentCaptures: [String: UIImage]
    let onRemove: ((RecordPhotoReference) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var references: [RecordPhotoReference]
    @State private var selectedID: String?
    @State private var zoomedPhotoID: String?
    @State private var confirmingRemoval = false
    @State private var selectedDetent: PresentationDetent = .medium

    init(references: [RecordPhotoReference], firstID: String? = nil, recentCaptures: [String: UIImage] = [:],
         onRemove: ((RecordPhotoReference) -> Void)?) {
        _references = State(initialValue: references)
        self.recentCaptures = recentCaptures
        self.onRemove = onRemove
        _selectedID = State(initialValue: firstID ?? references.first?.id)
    }

    private var selectedIndex: Int? {
        references.firstIndex { $0.id == selectedID }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(references) { reference in
                            RecordPhotoPreview(reference: reference, capturedImage: recentCaptures[reference.id],
                                               isSelected: selectedID == reference.id) { zoomed in
                                guard selectedID == reference.id else { return }
                                zoomedPhotoID = zoomed ? reference.id : nil
                            }
                                .containerRelativeFrame([.horizontal, .vertical])
                                .id(reference.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                // 写真の表示幅は保ち、周囲の余白だけを落ち着いた背景にする
                .background(SokonePalette(colorScheme: colorScheme).controlSurface)
                .scrollIndicators(.hidden)
                // スワイプと矢印で同じ写真IDを使い、ページの切り替えを一か所で管理する
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $selectedID)
                // 拡大中のドラッグは写真の移動に使い、通常倍率ならスワイプで次の写真へ進む
                .scrollDisabled(zoomedPhotoID != nil && zoomedPhotoID == selectedID)
                .onChange(of: selectedID) { _, id in
                    if zoomedPhotoID != id { zoomedPhotoID = nil }
                }
                // スワイプ中に選択が一時的に外れても写真の高さを保つ
                if 1 < references.count {
                    pageControls
                }
            }
            .sokoneCanvasBackground()
            .navigationTitle("写真")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if onRemove != nil {
                        Button("解除") { confirmingRemoval = true }
                            .disabled(selectedIndex == nil)
                            .tint(.red)
                            .accessibilityLabel("表示中の写真の添付を外す")
                    }
                }
            }
            .alert("写真の添付を解除しますか？", isPresented: $confirmingRemoval) {
                Button("解除", role: .destructive, action: detachSelectedPhoto)
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("この記録から写真の添付を外します。iOSの「写真」にある元の写真は削除されません。")
            }
        }
        // 写真の比率で高さを変えず、ハンドルで最大まで広げられるようにする
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    private var pageControls: some View {
        let colors = SokonePalette(colorScheme: colorScheme)
        let index = selectedIndex
        return HStack(spacing: 4) {
            SheetStepButton(forward: false, label: Text("前の写真")) {
                if let index { selectPhoto(at: index - 1) }
            }
            .disabled(index == nil || index == 0)

            // ドットから直接移動でき、選択位置は色と長さの両方で示す
            HStack(spacing: 0) {
                ForEach(references.indices, id: \.self) { position in
                    let selected = position == index
                    Button {
                        selectPhoto(at: position)
                    } label: {
                        Capsule()
                            .fill(selected ? colors.skyText : Color.secondary.opacity(0.5))
                            .frame(width: selected ? 18 : 8, height: 8)
                            .frame(maxWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("写真の位置")
                    .accessibilityValue("\(references.count)枚中\(position + 1)枚目")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .frame(maxWidth: CGFloat(references.count) * 44)

            SheetStepButton(forward: true, label: Text("次の写真")) {
                if let index { selectPhoto(at: index + 1) }
            }
            .disabled(index == nil || index == references.count - 1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(colors.controlSurface, in: Capsule())
        .padding(.top, 6)
        .padding(.horizontal, 6)
    }

    private func selectPhoto(at index: Int) {
        guard references.indices.contains(index) else { return }
        // 矢印1回につき、隣の写真IDを一度だけ指定する
        selectedID = references[index].id
    }

    private func detachSelectedPhoto() {
        guard let onRemove, let index = selectedIndex else { return }
        // 解除を許可した編集画面の下書きだけを更新する
        onRemove(references[index])
        references.remove(at: index)
        if references.isEmpty {
            dismiss()
        } else {
            selectedID = references[min(index, references.count - 1)].id
        }
    }
}

private struct RecordPhotoPreview: View {
    let reference: RecordPhotoReference
    let capturedImage: UIImage?
    let isSelected: Bool
    let onZoomChange: (Bool) -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadedImage: UIImage?
    @State private var isLoading = true
    @State private var reloadCount = 0

    private struct Request: Equatable {
        let isSelected: Bool
        let reloadCount: Int
    }

    var body: some View {
        Group {
            if let photo = loadedImage ?? capturedImage {
                ZoomableRecordPhoto(image: photo, isSelected: isSelected, onZoomChange: onZoomChange)
            } else if isLoading {
                ProgressView("写真を読み込み中")
            } else {
                ContentUnavailableView {
                    Label("添付した写真を表示できません", systemImage: "photo")
                } actions: {
                    accessAction
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Request(isSelected: isSelected, reloadCount: reloadCount)) {
            guard isSelected else { return }
            isLoading = true
            let result = await RecordPhotoLibrary.image(for: reference)
            guard !Task.isCancelled else { return }
            loadedImage = result
            isLoading = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reloadCount += 1 }
        }
    }

    @ViewBuilder
    private var accessAction: some View {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .notDetermined:
            Button("写真へのアクセスを許可") {
                Task {
                    _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                    reloadCount += 1
                }
            }
        case .denied, .limited:
            Button("写真へのアクセス設定") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        default:
            Button("再読み込み") { reloadCount += 1 }
        }
    }
}

// ピンチの中心を保って拡大し、拡大中は写真をドラッグして見渡せるようにする
private struct ZoomableRecordPhoto: UIViewRepresentable {
    let image: UIImage
    let isSelected: Bool
    let onZoomChange: (Bool) -> Void

    func makeUIView(context: Context) -> PhotoScrollView {
        PhotoScrollView(frame: .zero)
    }

    func updateUIView(_ view: PhotoScrollView, context: Context) {
        view.onZoomChange = onZoomChange
        view.show(image)
        // 矢印で別の写真に移った場合も、元の写真は初期倍率に戻す
        if !isSelected { view.setZoomScale(1, animated: false) }
    }

    final class PhotoScrollView: UIScrollView, UIScrollViewDelegate {
        private let photoView = UIImageView()
        private var fittedViewport: CGSize = .zero
        private var isZoomed = false
        var onZoomChange: ((Bool) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            minimumZoomScale = 1
            maximumZoomScale = 4
            contentInsetAdjustmentBehavior = .never
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            panGestureRecognizer.isEnabled = false
            photoView.contentMode = .scaleAspectFit
            addSubview(photoView)

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            doubleTap.numberOfTapsRequired = 2
            addGestureRecognizer(doubleTap)
            isAccessibilityElement = true
            accessibilityLabel = String(localized: "記録に添付した写真")
            accessibilityTraits = [.image, .adjustable]
            // VoiceOverでも拡大と縮小の操作を案内する
            accessibilityHint = String(localized: "上下にスワイプして拡大・縮小できます")
        }

        required init?(coder: NSCoder) { return nil }

        func show(_ image: UIImage) {
            guard photoView.image !== image else { return }
            if photoView.image?.size != image.size { fittedViewport = .zero }
            photoView.image = image
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let viewport = bounds.size
            guard viewport != fittedViewport,
                  let imageSize = photoView.image?.size,
                  0 < min(viewport.width, viewport.height, imageSize.width, imageSize.height) else { return }

            fittedViewport = viewport
            setZoomScale(1, animated: false)
            let scale = min(viewport.width / imageSize.width, viewport.height / imageSize.height)
            photoView.frame = CGRect(origin: .zero, size: CGSize(width: imageSize.width * scale, height: imageSize.height * scale))
            contentSize = photoView.frame.size
            centerPhoto()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photoView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerPhoto()
            let zoomed = 1.01 < zoomScale
            guard zoomed != isZoomed else { return }
            isZoomed = zoomed
            panGestureRecognizer.isEnabled = zoomed
            // レイアウト中にSwiftUIの状態を変更しない
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isZoomed == zoomed else { return }
                self.onZoomChange?(zoomed)
            }
        }

        private func centerPhoto() {
            let horizontal = max(0, (bounds.width - photoView.frame.width) / 2)
            let vertical = max(0, (bounds.height - photoView.frame.height) / 2)
            contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            // 縮小して収まる倍率に戻したら、写真を表示領域の中央に置く
            if !isZoomed { contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top) }
        }

        @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
            if isZoomed {
                setZoomScale(minimumZoomScale, animated: !UIAccessibility.isReduceMotionEnabled)
                return
            }
            let point = gesture.location(in: photoView)
            let size = CGSize(width: bounds.width / 2, height: bounds.height / 2)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                            width: size.width, height: size.height), animated: !UIAccessibility.isReduceMotionEnabled)
        }

        // 読み上げる時点の倍率を伝え、拡大中の文字列生成を避ける
        override var accessibilityValue: String? {
            get { Double(zoomScale).formatted(.percent.precision(.fractionLength(0))) }
            set { super.accessibilityValue = newValue }
        }

        override func accessibilityIncrement() {
            setZoomScale(min(maximumZoomScale, zoomScale + 1), animated: !UIAccessibility.isReduceMotionEnabled)
        }

        override func accessibilityDecrement() {
            setZoomScale(max(minimumZoomScale, zoomScale - 1), animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
}

private struct RecordPhotoCamera: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void

        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}
