// 商品追加シートでJANコードを読み取り、検索結果を入力欄に渡す

import AVFoundation
import SwiftUI
import Vision
import VisionKit

struct ProductBarcodeScanner: View {
    @Environment(\.dismiss) private var dismiss
    @State private var cameraEnabled = false
    @State private var cameraAvailable = false
    @State private var manualCode = ""
    @State private var lookupCode: ProductBarcode?
    @State private var lastCode: ProductBarcode?
    @State private var message: LocalizedStringKey?
    let onFound: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if cameraEnabled {
                        BarcodeCamera(onRead: startLookup, onFailure: stopCamera)
                            .frame(height: 240)
                            .listRowInsets(EdgeInsets())
                        Text("商品のバーコードをカメラに映してください")
                            .foregroundStyle(.secondary)
                    } else if cameraAvailable, lookupCode == nil {
                        Button("もう一度読み取る") { cameraEnabled = true }
                    }
                    TextField("JANコード", text: $manualCode)
                        .keyboardType(.numberPad)
                    Button("商品名を検索") {
                        if let code = ProductBarcode(manualCode) { startLookup(code) }
                    }
                    .disabled(ProductBarcode(manualCode) == nil || lookupCode != nil)
                } footer: {
                    Text("商品名の検索には、JANコードをOpen Food Factsに送信します")
                }

                if lookupCode != nil {
                    Section { ProgressView("商品名を検索中") }
                } else if let message {
                    Section {
                        Text(message)
                        if let lastCode, let url = webSearchURL(for: lastCode) {
                            Link("Webで検索", destination: url)
                        }
                    }
                }
            }
            .sokoneListBackground()
            .navigationTitle("バーコード読み取り")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Label("閉じる", systemImage: "chevron.down").labelStyle(.iconOnly)
                    }
                }
            }
        }
        .opaqueSheetBackground()
        .task { await prepareCamera() }
        .task(id: lookupCode) {
            if let lookupCode { await lookup(lookupCode) }
        }
    }

    @MainActor
    private func prepareCamera() async {
        guard DataScannerViewController.isSupported else {
            stopCamera()
            return
        }
        let authorized: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .notDetermined: authorized = await AVCaptureDevice.requestAccess(for: .video)
        default: authorized = false
        }
        guard !Task.isCancelled else { return }
        guard authorized, DataScannerViewController.isAvailable else {
            stopCamera()
            return
        }
        cameraAvailable = true
        if lookupCode == nil && lastCode == nil { cameraEnabled = true }
    }

    private func stopCamera() {
        // カメラが使えない場合も、同じシートでJANコードを入力できる
        cameraEnabled = false
        cameraAvailable = false
        if lookupCode == nil, lastCode == nil {
            message = "カメラで読み取れない場合は、JANコードを入力してください"
        }
    }

    private func startLookup(_ code: ProductBarcode) {
        guard lookupCode == nil else { return }
        cameraEnabled = false
        manualCode = code.digits
        message = nil
        lastCode = code
        lookupCode = code
    }

    @MainActor
    private func lookup(_ code: ProductBarcode) async {
        do {
            let productName = try await ProductBarcodeLookup().lookup(code)
            guard !Task.isCancelled else { return }
            onFound(productName)
            dismiss()
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case ProductBarcodeLookup.LookupError.noMatch:
                message = "このJANコードの商品名が見つかりませんでした"
            default:
                message = "商品名を検索できませんでした。もう一度試すか、Webで検索できます"
            }
            lookupCode = nil
        }
    }

    private func webSearchURL(for code: ProductBarcode) -> URL? {
        var url = URLComponents(string: "https://search.yahoo.co.jp/search")
        url?.queryItems = [URLQueryItem(name: "p", value: code.digits)]
        return url?.url
    }
}

private struct BarcodeCamera: UIViewControllerRepresentable {
    let onRead: (ProductBarcode) -> Void
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onRead: onRead, onFailure: onFailure) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        // JAN-8とJAN-13だけを認識し、QRコードなどを商品照会に使わない
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.ean8, .ean13])],
                                                   qualityLevel: .balanced, recognizesMultipleItems: false,
                                                   isGuidanceEnabled: true, isHighlightingEnabled: true)
        let coordinator = context.coordinator
        controller.delegate = coordinator
        Task { @MainActor [weak controller] in
            guard let controller, !coordinator.finished else { return }
            do { try controller.startScanning() } catch { coordinator.fail() }
        }
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.finished = true
        controller.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onRead: (ProductBarcode) -> Void
        let onFailure: () -> Void
        var finished = false

        init(onRead: @escaping (ProductBarcode) -> Void, onFailure: @escaping () -> Void) {
            self.onRead = onRead
            self.onFailure = onFailure
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !finished else { return }
            for item in addedItems {
                guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue,
                      let code = ProductBarcode(payload) else { continue }
                // 同じバーコードが何度映っても、検索を一度だけ開始する
                finished = true
                scanner.stopScanning()
                onRead(code)
                return
            }
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            fail()
        }

        func fail() {
            guard !finished else { return }
            finished = true
            onFailure()
        }
    }
}
