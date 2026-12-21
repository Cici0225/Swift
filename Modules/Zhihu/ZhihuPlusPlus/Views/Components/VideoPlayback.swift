import AVKit
import UIKit

/// 正文里的一个知乎视频。`play_info` 需要视频所属的内容 ID 和类型，同 Android 版 `fetchHighestQualityZhihuVideoUrl`。
struct VideoTarget: Hashable {
    var videoID: String
    var contentID: String
    var contentType: String

    /// 正文模板中使用的内部链接，点击后由 `LinkResolver` 还原。
    var internalURL: String {
        "\(LinkResolver.internalScheme)://video/\(videoID)?content_id=\(contentID)&content_type=\(contentType)"
    }
}

/// 用系统播放器全屏播放知乎视频：先弹出播放器，再取最高码率的 mp4 地址开始播放。
@MainActor
enum VideoPlayback {
    static func play(_ target: VideoTarget) {
        guard let presenter = topViewController() else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let controller = AVPlayerViewController()
        controller.modalPresentationStyle = .fullScreen
        presenter.present(controller, animated: true)
        Task {
            do {
                let url = try await highestQualityURL(target)
                let player = AVPlayer(url: url)
                controller.player = player
                player.play()
            } catch {
                controller.dismiss(animated: true) {
                    let alert = UIAlertController(title: "视频播放失败", message: error.asZhihuError.message, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "好", style: .cancel))
                    topViewController()?.present(alert, animated: true)
                }
            }
        }
    }

    private static func highestQualityURL(_ target: VideoTarget) async throws -> URL {
        let json = try await ZhihuClient.shared.json(
            .post,
            "https://www.zhihu.com/api/v4/video/play_info?r=\(target.videoID)",
            json: [
                "content_id": target.contentID,
                "content_type_str": target.contentType,
                "video_id": target.videoID,
                "scene_code": "answer_detail_web",
                "is_only_video": true,
            ],
            headers: ["x-app-za": "OS=webplayer", "x-referer": ""]
        )
        let best = json["video_play"]["playlist"]["mp4"].array.max { $0["bitrate"].intValue < $1["bitrate"].intValue }
        guard let string = best?["url"].array.first?.nonEmptyString, let url = URL(string: string) else {
            throw ZhihuError(message: "没有找到可播放的视频地址")
        }
        return url
    }

    private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController, !presented.isBeingDismissed {
            controller = presented
        }
        return controller
    }
}
