import SwiftUI
import UIKit

/// 画像の取得と縮小済みキャッシュ。アイコンなど認証の要る画像にはトークンを付ける。
actor ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSURL, UIImage>()
    private var running: [URL: Task<UIImage?, Never>] = [:]

    init() { cache.totalCostLimit = 128 << 20 }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    func image(_ url: URL, token: String?) async -> UIImage? {
        if let i = cache.object(forKey: url as NSURL) { return i }
        if let t = running[url] { return await t.value }
        let t = Task<UIImage?, Never> {
            var r = URLRequest(url: url)
            if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            guard let (data, resp) = try? await URLSession.shared.data(for: r),
                  (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let img = UIImage(data: data) else { return nil }
            return await img.byPreparingForDisplay() ?? img
        }
        running[url] = t
        let img = await t.value
        running[url] = nil
        if let img { cache.setObject(img, forKey: url as NSURL, cost: Int(img.size.width * img.size.height * img.scale * img.scale * 4)) }
        return img
    }

    func remove(_ url: URL) { cache.removeObject(forKey: url as NSURL) }
}

struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    var authorized = false
    var contentMode: ContentMode = .fill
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
            if let c = await ImageLoader.shared.cached(url) { image = c; return }
            image = nil
            let loaded = await ImageLoader.shared.image(url, token: authorized ? model.client?.token : nil)
            withAnimation(.easeOut(duration: 0.15)) { image = loaded }
        }
    }
}

extension RemoteImage where Placeholder == Color {
    init(url: URL?, authorized: Bool = false, contentMode: ContentMode = .fill) {
        self.init(url: url, authorized: authorized, contentMode: contentMode) { Color(.tertiarySystemFill) }
    }
}
