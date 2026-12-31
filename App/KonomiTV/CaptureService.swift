import KonomiCore
import Photos
import UIKit

/// 再生中の映像を静止画にして、写真ライブラリとサーバーに保存する。
enum CaptureService {
    /// L 字画面の切り取りとコメントの合成。
    static func compose(_ image: UIImage, crop: CGRect?, overlay: UIImage?) -> UIImage {
        guard crop != nil || overlay != nil else { return image }
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in
            let r = crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            image.draw(in: CGRect(x: -r.minX / r.width * size.width, y: -r.minY / r.height * size.height,
                                  width: size.width / r.width, height: size.height / r.height))
            if let overlay {
                let w = overlay.size.width * size.height / max(overlay.size.height, 1)
                overlay.draw(in: CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height))
            }
        }
    }

    static func jpeg(_ image: UIImage, metadata: CaptureMetadata) -> Data? {
        guard let data = image.jpegData(compressionQuality: 0.95) else { return nil }
        return (try? CaptureExif.insert(metadata, into: data)) ?? data
    }

    /// 保存する。失敗したら理由を返す。
    static func save(_ jpeg: Data, name: String, mode: CaptureSaveMode, client: APIClient?) async -> String? {
        var errors: [String] = []
        if mode != .uploadServer { if let e = await saveToPhotos(jpeg, name: name) { errors.append(e) } }
        if mode != .browser, let client {
            do { try await client.uploadCapture(jpeg, filename: name) }
            catch { errors.append("サーバーに保存できませんでした。\(error.localizedDescription)") }
        }
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    static func saveToPhotos(_ jpeg: Data, name: String) async -> String? {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return "写真ライブラリへのアクセスが許可されていません。" }
        do {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                let o = PHAssetResourceCreationOptions()
                o.originalFilename = name
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: jpeg, options: o)
            }
            return nil
        } catch { return error.localizedDescription }
    }

    /// 投稿する画像に番組名を入れる (本家の「ウォーターマーク」)。
    static func watermark(_ jpeg: Data, text: String, position: WatermarkPosition) -> Data {
        guard position != .none, !text.isEmpty, let image = UIImage(data: jpeg) else { return jpeg }
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: size, format: f).jpegData(withCompressionQuality: 0.95) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
            let shadow = NSShadow()
            shadow.shadowColor = UIColor.black.withAlphaComponent(0.7)
            shadow.shadowBlurRadius = 4
            let s = NSAttributedString(string: text, attributes: [
                .font: UIFont.boldSystemFont(ofSize: 22), .foregroundColor: UIColor.white.withAlphaComponent(0.7), .shadow: shadow,
            ])
            let t = s.size()
            let left = position == .topLeft || position == .bottomLeft, top = position == .topLeft || position == .topRight
            s.draw(at: CGPoint(x: left ? 16 : size.width - t.width - 16, y: top ? 12 : size.height - t.height - 12))
        }
    }
}
