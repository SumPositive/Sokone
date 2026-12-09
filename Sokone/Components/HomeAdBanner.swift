//
//  ホームの広告帯
//  タイトルの下に広告の枠を常に確保し、受信に成功したら中に表示する
//

@preconcurrency import GoogleMobileAds
import SwiftUI
import UIKit

struct HomeAdBanner: View {
    @State private var hasAd = false

    var body: some View {
        if let adUnitID = HomeAds.unitID {
            ViewThatFits(in: .horizontal) {
                banner(adUnitID: adUnitID)
                Color.clear.frame(height: 0)
            }
            .frame(maxWidth: .infinity)
            // 読み込み前から広告の枠を確保し、表示されたときに画面がずれないようにする
            .background(Color(uiColor: .tertiarySystemFill))
            .overlay(alignment: .bottom) {
                Divider().accessibilityHidden(true)
            }
        }
    }

    private func banner(adUnitID: String) -> some View {
        BannerHost(adUnitID: adUnitID) { hasAd = true }
            .frame(width: 320, height: 50)
            .opacity(hasAd ? 1 : 0)
            .allowsHitTesting(hasAd)
            .accessibilityHidden(!hasAd)
            // 上は見出しの文字だけでタップできる物がないため余白なし。
            // 下は戻る・保存などのボタンに近いため、誤タップ防止に16ptを保つ
            .padding(.bottom, 16)
    }
}

@MainActor
private enum HomeAds {
    static let unitID: String? = {
        #if DEBUG
        // 開発時は Google の固定サイズバナーのテスト ID を使う
        return "ca-app-pub-3940256099942544/2934735716"
        #else
        guard let appID = Bundle.main.object(forInfoDictionaryKey: "GADApplicationIdentifier") as? String,
              let unitID = Bundle.main.object(forInfoDictionaryKey: "SokoneBannerAdUnitID") as? String,
              appID.hasPrefix("ca-app-pub-"), appID.contains("~"),
              unitID.hasPrefix("ca-app-pub-"), unitID.contains("/"),
              !appID.hasPrefix("ca-app-pub-3940256099942544~"),
              !unitID.hasPrefix("ca-app-pub-3940256099942544/") else { return nil }
        return unitID
        #endif
    }()

    // ホームを開き直しても SDK の初期化は一度だけにする
    static let startup = Task { _ = await MobileAds.shared.start() }
}

private struct BannerHost: UIViewControllerRepresentable {
    let adUnitID: String
    let onLoad: () -> Void

    func makeUIViewController(context: Context) -> BannerController {
        BannerController(adUnitID: adUnitID, onLoad: onLoad)
    }

    func updateUIViewController(_ controller: BannerController, context: Context) {
        controller.onLoad = onLoad
    }
}

private final class BannerController: UIViewController, BannerViewDelegate {
    private let adUnitID: String
    private let banner = BannerView(adSize: AdSizeBanner)
    var onLoad: () -> Void

    init(adUnitID: String, onLoad: @escaping () -> Void) {
        self.adUnitID = adUnitID
        self.onLoad = onLoad
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("コードから生成します") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 広告を開くときは、このバナーを載せている画面から表示する
        banner.rootViewController = self
        banner.adUnitID = adUnitID
        banner.delegate = self
        banner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            banner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            banner.widthAnchor.constraint(equalToConstant: 320),
            banner.heightAnchor.constraint(equalToConstant: 50)
        ])
        Task { [weak self] in
            await HomeAds.startup.value
            guard let self else { return }
            let request = Request()
            let extras = Extras()
            extras.additionalParameters = ["npa": "1"]
            request.register(extras)
            banner.load(request)
        }
    }

    func bannerViewDidReceiveAd(_ bannerView: BannerView) {
        onLoad()
    }
}
