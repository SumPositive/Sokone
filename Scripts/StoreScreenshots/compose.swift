// 撮影済みの画面写真と取扱説明の共通文言から、App Store 用の PNG を作る
import AppKit
import WebKit

struct Copy: Decodable {
    let tab, title, text: String
}

struct Scene: Decodable {
    let source, file, tone, lightColor: String
    let ja: Copy
}

struct Device: Decodable {
    let name: String
    let width, height, textHeight, screenWidth, panelWidth: Int
    let history, buyTime: [[Double]]
}

struct Showcase: Decodable {
    let scenes: [Scene]
    let devices: [Device]
}

func option(_ flag: String) -> String? {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: flag), args.indices.contains(index + 1) else { return nil }
    return args[index + 1]
}

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

let workFiles = FileManager.default
let configurationFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("showcase.json")
let showcase = try JSONDecoder().decode(Showcase.self, from: Data(contentsOf: configurationFile))
let source = URL(fileURLWithPath: option("--src") ?? "fastlane/screenshots").appendingPathComponent("ja")
let output = URL(fileURLWithPath: option("--out") ?? "fastlane/screenshots_store").appendingPathComponent("ja")
let theme = option("--theme") ?? "light"
guard ["dark", "light"].contains(theme) else { fail("背景は dark または light を指定してください") }

// 外付けディスクの画像も WebKit で読み込めるよう、一時フォルダに集める
let work = workFiles.temporaryDirectory.appendingPathComponent("sokone-showcase-\(UUID().uuidString)")
try workFiles.createDirectory(at: work, withIntermediateDirectories: true)
try workFiles.createDirectory(at: output, withIntermediateDirectories: true)

func loadImage(_ url: URL) -> CGImage {
    guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(file, 0, nil) else { fail("画面写真がありません: \(url.path)") }
    return image
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        fail("PNGを書き出せません: \(url.path)")
    }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { fail("PNGを書き出せません: \(url.path)") }
}

func opaqueImage(_ image: CGImage, for device: Device) -> CGImage {
    // App Store の指定サイズにそろえ、アルファチャンネルを外す
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: device.width, height: device.height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: device.width, height: device.height))
    return context.makeImage()!
}

func prepareImages(for scene: Scene, on device: Device) -> String {
    let image = loadImage(source.appendingPathComponent("\(device.name)-\(scene.source).png"))
    // 機種と場面ごとに名前を分け、WebKit が直前の画像を再利用しないようにする
    let imageName = "\(device.width)-\(scene.file)"
    let crops = scene.file == "02PriceHistory" ? device.history : device.buyTime
    let isCatalog = scene.file == "01Catalog"
    if isCatalog {
        let file = "\(imageName)-screen.png"
        writePNG(image, to: work.appendingPathComponent(file))
        return "<div class='screen'><img src='\(file)' alt=''></div>"
    }
    return crops.enumerated().map { index, box in
        // 写真の上端を原点とする比率で切り抜き、機種ごとに数字と軸を残す
        let rect = CGRect(x: box[0] * Double(image.width), y: box[1] * Double(image.height),
                          width: (box[2] - box[0]) * Double(image.width),
                          height: (box[3] - box[1]) * Double(image.height)).integral
        guard let crop = image.cropping(to: rect) else { fail("価格パネルを切り抜けません: \(device.name)") }
        let file = "\(imageName)-panel-\(index).png"
        writePNG(crop, to: work.appendingPathComponent(file))
        return "<div class='panel'><img src='\(file)' alt=''></div>"
    }.joined()
}

func page(for scene: Scene, on device: Device) -> String {
    let view = prepareImages(for: scene, on: device)
    let scale = Double(device.width) / 1320
    // 横幅の広い機種でも見出しが下の画面写真に食い込まないようにする
    let textScale = min(scale, device.height < 2300 ? 0.98 : 1.20)
    let isCatalog = scene.file == "01Catalog"
    let tilt = scene.file == "02PriceHistory" ? -2 : 2
    return """
    <!doctype html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><style>
    * { box-sizing: border-box; margin: 0; }
    html, body { width: \(device.width)px; height: \(device.height)px; overflow: hidden; }
    body {
      --tone: \(scene.tone);
      --light-color: \(scene.lightColor);
      isolation: isolate; position: relative; -webkit-text-size-adjust: 100%;
      font-family: -apple-system, "Hiragino Sans", sans-serif; color: #fefeff;
      background: linear-gradient(180deg, color-mix(in srgb, var(--tone) 12%, #10192a),
        color-mix(in srgb, var(--tone) 24%, #10192a) 50%, color-mix(in srgb, var(--tone) 62%, #10192a));
    }
    .grid { position: absolute; z-index: -1; inset: 41% 0 0; opacity: .36;
      background: repeating-linear-gradient(0deg, transparent 0 159px, #88b2ce66 159px 161px); }
    .band { position: absolute; z-index: -1; inset: 61% 0 0;
      background: linear-gradient(#59cf8a15, #59cf8a35); border-top: 3px solid #5dbcff; }
    .text { padding: \(Int(105 * textScale))px \(Int(96 * scale))px 24px; min-height: \(device.textHeight)px; }
    .tab { display: inline-block; background: var(--tone); color: white; border-radius: 999px;
      box-shadow: inset 0 0 0 2px #f4d892a6;
      padding: .23em .85em; font-size: \(Int(47 * textScale))px; font-weight: 700; }
    h1 { margin-top: .22em; font-size: \(Int(92 * textScale))px; line-height: 1.25; font-weight: 850; }
    p { margin-top: .48em; font-size: \(Int(47 * textScale))px; line-height: 1.48; font-weight: 550; }
    h1, p { word-break: keep-all; overflow-wrap: anywhere; text-wrap: balance; }
    main { position: relative; height: \(device.height - device.textHeight)px;
      display: flex; flex-direction: column; align-items: center;
      justify-content: \(isCatalog ? "flex-start" : "center"); gap: \(Int(50 * scale))px; }
    img { display: block; width: 100%; }
    .screen, .panel { flex: none; overflow: hidden; background: white;
      box-shadow: 0 0 0 2px #d6ebff55, 0 30px 76px #070e22aa; }
    .screen { width: \(device.screenWidth)px; border: \(Int(22 * scale))px solid #1d1d1f;
      border-radius: \(Int(94 * scale))px; }
    .panel { width: \(device.panelWidth)px; border-radius: \(Int(52 * scale))px; transform: rotate(\(tilt)deg); }
    .panel + .panel { width: \(Int(Double(device.panelWidth) * 0.90))px; transform: rotate(\(-tilt)deg); }

    /* 明るい版は場面ごとに色を変え、グラフの点と目盛を背景に薄く添える */
    body.light {
      color: #17253a;
      background:
        radial-gradient(ellipse 45% 31% at 97% 16%, #ffffffb3, transparent 100%),
        linear-gradient(164deg, color-mix(in srgb, var(--light-color) 24%, white),
          color-mix(in srgb, var(--light-color) 48%, white) 58%,
          color-mix(in srgb, var(--light-color) 75%, white));
    }
    .light .grid { inset: 34% 0 0; opacity: 0.55;
      background: repeating-linear-gradient(0deg, transparent 0 145px, #ffffffad 145px 148px); }
    .light .band {
      background: linear-gradient(#ffffff20, #ffffff45);
      border-top: 3px solid #ffffffc9;
    }
    .light .band::before, .light .band::after {
      content: ""; position: absolute; top: -15px; width: 28px; aspect-ratio: 1;
      border-radius: 50%; background: var(--light-color); border: 4px solid #fffdfa;
    }
    .light .band::before { left: 4%; }
    .light .band::after { right: 4%; }
    .light .tab {
      color: var(--tone); background: #ffffffd9;
      box-shadow: 0 5px 18px #17253a18;
    }
    .light .screen, .light .panel { box-shadow: 0 0 0 2px #ffffffc9, 0 26px 60px #17253a32; }
    .light .screen { border-color: #fffdfa; }
    </style><body class="\(theme)">
    <div class="grid"></div><div class="band"></div>
    <div class="text"><span class="tab">\(scene.ja.tab)</span><h1>\(scene.ja.title)</h1><p>\(scene.ja.text)</p></div>
    <main>\(view)</main>
    </body></html>
    """
}

final class Renderer: NSObject, WKNavigationDelegate {
    private var jobs = showcase.devices.flatMap { device in showcase.scenes.map { ($0, device) } }
    private let web = WKWebView(frame: .zero)
    private var rendered = 0

    override init() {
        super.init()
        web.navigationDelegate = self
    }

    func next() {
        guard let (scene, device) = jobs.first else {
            try? workFiles.removeItem(at: work)
            print("\(rendered) 枚を書き出しました: \(output.path)")
            exit(0)
        }
        web.setFrameSize(NSSize(width: device.width, height: device.height))
        let url = work.appendingPathComponent("\(device.width)-\(scene.file).html")
        do { try page(for: scene, on: device).write(to: url, atomically: true, encoding: .utf8) }
        catch { fail("合成ページを書き出せません: \(error.localizedDescription)") }
        web.loadFileURL(url, allowingReadAccessTo: work)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let (scene, device) = jobs.removeFirst()
        let check = "[[...document.images].every(i => i.complete && 0 < i.naturalWidth), document.querySelector('.text').offsetHeight]"
        webView.evaluateJavaScript(check) { result, _ in
            let values = result as? [Any] ?? []
            guard values.first as? Bool == true else { fail("画面写真を読み込めません: \(device.name)-\(scene.file)") }
            if let height = values.last as? Int, device.textHeight < height {
                print("注意: 見出しが \(height - device.textHeight)px はみ出しました: \(device.name)-\(scene.file)")
            }
            webView.takeSnapshot(with: nil) { image, error in
                guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    fail("合成画像を取得できません: \(String(describing: error))")
                }
                let name = "\(device.name)-\(scene.file).png"
                writePNG(opaqueImage(cg, for: device), to: output.appendingPathComponent(name))
                self.rendered += 1
                self.next()
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail("合成ページを表示できません: \(error.localizedDescription)")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let renderer = Renderer()
renderer.next()
app.run()
