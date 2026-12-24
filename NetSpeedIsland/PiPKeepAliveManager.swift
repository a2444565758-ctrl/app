import AVFoundation
import AVKit
import Combine
import UIKit

/// 0.1pt 隐藏画中画保活。
/// 思路参考开源项目 GlobalRefresh-PiP (https://github.com/Yoroin/GlobalRefresh-PiP)
/// 原项目基于 CaiWanFeng/PiP (https://github.com/CaiWanFeng/PiP)，保留原作者署名。
/// 仅使用 Apple 公开 API：AVPictureInPictureVideoCallViewController + preferredContentSize。
final class PiPKeepAliveManager: NSObject, AVPictureInPictureControllerDelegate {
    static let shared = PiPKeepAliveManager()

    @Published var status: String = "未开启"
    @Published var isActive: Bool = false

    private var controller: AVPictureInPictureController?
    private var contentController: AVPictureInPictureVideoCallViewController?
    private weak var sourceView: UIView?
    private var shouldAutoRestart = false
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// 需在具体用户点击（如「开始监控」）的同步调用栈中调用
    func start(from view: UIView?) {
        guard isSupported else {
            status = "此设备不支持画中画"
            return
        }
        guard let view else {
            status = "等待视图就绪，请再点一次开始监控"
            return
        }
        sourceView = view
        shouldAutoRestart = true

        // VideoCall PiP 需要有已激活的 playback 音频会话
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        if controller == nil {
            setupController()
        }
        guard let controller else { return }
        if !controller.isPictureInPictureActive {
            controller.startPictureInPicture()
        }
    }

    func stop() {
        shouldAutoRestart = false
        endBackgroundTask()
        controller?.stopPictureInPicture()
        controller = nil
        contentController = nil
        isActive = false
        status = "已关闭"
    }

    private func setupController() {
        guard let sourceView else { return }

        let content = AVPictureInPictureVideoCallViewController()
        content.preferredContentSize = CGSize(width: 300, height: 0.1)
        content.view.backgroundColor = .clear
        content.view.isOpaque = false
        content.view.layer.backgroundColor = UIColor.clear.cgColor
        content.view.layer.isOpaque = false
        content.view.clipsToBounds = true
        contentController = content

        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceView,
            contentViewController: content
        )
        guard let pip = AVPictureInPictureController(contentSource: source) else {
            status = "画中画控制器初始化失败"
            return
        }
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        controller = pip
    }

    // MARK: - AVPictureInPictureControllerDelegate

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isActive = true
        status = "0.1pt 隐藏小窗运行中"
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isActive = false
        status = "小窗已停止（可能被其他画中画挤掉）"
        guard shouldAutoRestart else { return }
        // 仅在后台回前台后自动恢复；后台无法由代码重新拉起 PiP
        if UIApplication.shared.applicationState == .active {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, self.shouldAutoRestart else { return }
                self.controller?.startPictureInPicture()
            }
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        isActive = false
        status = "小窗启动失败：\(error.localizedDescription)"
    }

    // MARK: - 前后台

    @objc private func appDidEnterBackground() {
        guard shouldAutoRestart, isActive else { return }
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "NetSpeedPiP") { [weak self] in
            self?.endBackgroundTask()
        }
    }

    @objc private func appDidBecomeActive() {
        endBackgroundTask()
        if shouldAutoRestart, let controller, !controller.isPictureInPictureActive {
            controller.startPictureInPicture()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
