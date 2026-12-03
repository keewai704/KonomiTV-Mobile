import AVFoundation
import CoreImage
import KonomiCore
import Photos
import UIKit

/// 再生中の映像を静止画にして、写真ライブラリとサーバーに保存する。
enum CaptureService {
    enum Outcome { case saved, failed(String) }

    static func save(_ image: UIImage, settings: AppSettings, client: APIClient?) async -> Outcome {
        guard let jpeg = image.jpegData(compressionQuality: 0.92) else { return .failed("画像を作れませんでした。") }
        var errors: [String] = []
        if settings.captureSavesToPhotos {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            if status == .authorized || status == .limited {
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetCreationRequest.forAsset().addResource(with: .photo, data: jpeg, options: nil)
                    }
                } catch { errors.append(error.localizedDescription) }
            } else {
                errors.append("写真ライブラリへのアクセスが許可されていません。")
            }
        }
        if settings.captureUploadsToServer, let client, client.token != nil {
            let name = "Capture_\(Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).dateTimeSeparator(.standard)))"
                .replacingOccurrences(of: ":", with: "-") + ".jpg"
            do { try await client.uploadCapture(jpeg, filename: name) } catch { errors.append(error.localizedDescription) }
        }
        return errors.isEmpty ? .saved : .failed(errors.joined(separator: "\n"))
    }
}

/// AVPlayer の現在のフレームを取り出す。
final class VideoFrameGrabber {
    var output: AVPlayerItemVideoOutput?
    private let context = CIContext()

    func attach(to item: AVPlayerItem) {
        let o = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(o)
        output = o
    }

    func grab(at time: CMTime) -> UIImage? {
        guard let output, let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        let ci = CIImage(cvPixelBuffer: buffer)
        guard let cg = context.createCGImage(ci, from: ci.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
