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
    private var startAttempts = 0
    private var retryWorkItem: DispatchWorkItem?
    private var lastFailure: String = "无"
    private var audioSessionActivated = false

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
        if let view { sourceView = view }
        guard isSupported else {
            status = "此设备不支持画中画"
            lastFailure = "isPictureInPictureSupported() == false"
            return
        }
        shouldAutoRestart = true
        startAttempts = 0
        lastFailure = "无"

        // VideoCall PiP 需要有已激活的 playback 音频会话
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            audioSessionActivated = true
        } catch {
            audioSessionActivated = false
            lastFailure = "音频会话激活失败：\(error.localizedDescription)"
        }

        attemptStart()
    }

    private func attemptStart() {
        retryWorkItem?.cancel()
        guard shouldAutoRestart else { return }

        if controller?.isPictureInPictureActive == true {
            isActive = true
            status = "0.1pt 隐藏小窗运行中"
            return
        }

        startAttempts += 1
        guard let sourceView, sourceView.window != nil else {
            status = "等待视图就绪，重试中 (\(startAttempts)/5)"
            lastFailure = "sourceView.window == nil"
            scheduleRetry()
            return
        }

        if controller == nil {
            setupController()
        }
        guard let controller else {
            status = "画中画控制器初始化失败"
            return
        }

        status = "正在拉起小窗 (\(startAttempts)/5)"
        controller.startPictureInPicture()
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard shouldAutoRestart else { return }
        guard startAttempts < 5 else {
            if controller?.isPictureInPictureActive != true {
                status = "小窗启动失败（重试 5 次仍未激活）"
            }
            return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.shouldAutoRestart else { return }
            if self.controller?.isPictureInPictureActive == true { return }
            self.attemptStart()
        }
        retryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    func stop() {
        shouldAutoRestart = false
        retryWorkItem?.cancel()
        retryWorkItem = nil
        endBackgroundTask()
        controller?.stopPictureInPicture()
        controller = nil
        contentController = nil
        audioSessionActivated = false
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
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        controller = pip
    }

    // MARK: - AVPictureInPictureControllerDelegate

    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        retryWorkItem?.cancel()
        isActive = true
        status = "0.1pt 隐藏小窗运行中"
        lastFailure = "无"
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isActive = false
        status = "小窗已停止（可能被其他画中画挤掉）"
        guard shouldAutoRestart else { return }
        // 仅在后台回前台后自动恢复；后台无法由代码重新拉起 PiP
        if UIApplication.shared.applicationState == .active {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, self.shouldAutoRestart else { return }
                self.startAttempts = 0
                self.attemptStart()
            }
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        isActive = false
        lastFailure = error.localizedDescription
        status = "小窗启动失败：\(error.localizedDescription)"
        scheduleRetry()
    }

    // MARK: - 诊断

    func makeDiagnostic() -> String {
        let session = AVAudioSession.sharedInstance()
        let srcInfo: String
        if let sourceView {
            let alphaText = String(format: "%.2f", sourceView.alpha)
            srcInfo = "window=\(sourceView.window != nil),size=\(Int(sourceView.bounds.width))x\(Int(sourceView.bounds.height)),alpha=\(alphaText)"
        } else {
            srcInfo = "nil"
        }
        return """
        PiP: supported=\(isSupported), active=\(isActive), attempts=\(startAttempts), controller=\(controller != nil)
        sourceView: \(srcInfo)
        audio: category=\(session.category.rawValue), audioActivated=\(audioSessionActivated), other=\(session.isOtherAudioPlaying)
        PiP失败原因: \(lastFailure)
        """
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
        if shouldAutoRestart, controller != nil, !(controller?.isPictureInPictureActive ?? false) {
            startAttempts = 0
            attemptStart()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
