//
//  ホームの広告帯
//  広告の受信に成功したときだけタイトルの下に表示する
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
            .background {
                if hasAd { Color(uiColor: .tertiarySystemFill) }
            }
            .overlay(alignment: .bottom) {
                if hasAd { Divider().accessibilityHidden(true) }
            }
        }
    }

    private func banner(adUnitID: String) -> some View {
        BannerHost(adUnitID: adUnitID) { hasAd = true }
            .frame(width: 320, height: hasAd ? 50 : 0)
            .clipped()
            .allowsHitTesting(hasAd)
            .accessibilityHidden(!hasAd)
            .padding(.vertical, hasAd ? 16 : 0)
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
