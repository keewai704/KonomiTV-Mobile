import SwiftUI
import UIKit

/// 画像の取得と縮小済みキャッシュ。アイコンなど認証の要る画像にはトークンを付ける。
actor ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSURL, UIImage>()
    private var running: [URL: Task<UIImage?, Never>] = [:]

    init() { cache.totalCostLimit = 128 << 20 }

    /// 縮小した画像は、元の大きさの画像と別の名前で覚えておく。
    private func key(_ url: URL, _ maxPixel: CGFloat?) -> URL { maxPixel.map { url.appending(queryItems: [URLQueryItem(name: "_max", value: "\(Int($0))")]) } ?? url }

    func cached(_ url: URL, maxPixel: CGFloat? = nil) -> UIImage? { cache.object(forKey: key(url, maxPixel) as NSURL) }

    /// `maxPixel` を渡すと、長辺をその画素数まで縮める (一覧で原寸の画像を大量に持たないため)。
    func image(_ url: URL, token: String?, maxPixel: CGFloat? = nil) async -> UIImage? {
        let key = key(url, maxPixel)
        if let i = cache.object(forKey: key as NSURL) { return i }
        if let t = running[key] { return await t.value }
        let t = Task<UIImage?, Never> {
            var r = URLRequest(url: url)
            if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            guard let (data, resp) = try? await URLSession.shared.data(for: r),
                  (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let img = UIImage(data: data) else { return nil }
            let long = max(img.size.width, img.size.height) * img.scale
            if let maxPixel, long > maxPixel {
                let size = CGSize(width: img.size.width * img.scale * maxPixel / long, height: img.size.height * img.scale * maxPixel / long)
                return await img.byPreparingThumbnail(ofSize: size) ?? img
            }
            return await img.byPreparingForDisplay() ?? img
        }
        running[key] = t
        let img = await t.value
        running[key] = nil
        if let img { cache.setObject(img, forKey: key as NSURL, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4)) }
        return img
    }

    func remove(_ url: URL) { cache.removeObject(forKey: url as NSURL) }
}

struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    var authorized = false
    var contentMode: ContentMode = .fill
    var maxPixel: CGFloat?
    @ViewBuilder var placeholder: () -> Placeholder

    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let c = await ImageLoader.shared.cached(url, maxPixel: maxPixel) { image = c; return }
            image = nil
            let loaded = await ImageLoader.shared.image(url, token: authorized ? model.client?.token : nil, maxPixel: maxPixel)
            withAnimation(.easeOut(duration: 0.15)) { image = loaded }
        }
    }
}

extension RemoteImage where Placeholder == Color {
    init(url: URL?, authorized: Bool = false, contentMode: ContentMode = .fill, maxPixel: CGFloat? = nil) {
        self.init(url: url, authorized: authorized, contentMode: contentMode, maxPixel: maxPixel) { Color(.tertiarySystemFill) }
    }
}
