import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// 画中画视频源视图：AVPlayerLayer 作为画中画画面
final class PiPSourceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = UIColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 把同一个 PiPSourceView 放进 SwiftUI 作为预览卡片；必须始终是同一个视图实例，画中画绑定的是这个图层
struct PiPSourcePreview: UIViewRepresentable {
    let view: PiPSourceView

    func makeUIView(context: Context) -> PiPSourceView { view }

    func updateUIView(_ uiView: PiPSourceView, context: Context) {}
}

/// 画中画保活（实验：AVPlayer 变体）：
/// 用系统标准视频画中画（AVPlayerLayer + AVPictureInPictureController），循环播放一段极小的纯黑静音视频
/// （pip_black.mp4，打包在 App 内）。画中画处于播放中时系统把 App 当成媒体播放状态，后台进程不被挂起；
/// 把画中画小窗拖到屏幕边缘，系统会自动把它收成一个带箭头的小耳朵。
/// 本变体的目的：验证"真正在播放视频"的 AVPlayer 画中画是否不再压掉本 App 的灵动岛实时活动。
final class PiPKeepAliveController: NSObject {
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    let sourceView = PiPSourceView()
    private(set) var isPossible = false
    private(set) var lastError = ""
    var isActive: Bool { controller?.isPictureInPictureActive ?? false }
    var isPlaying: Bool { player?.timeControlStatus == .playing }

    /// 关键事件（写进诊断的关键事件时间线）
    var onEvent: ((String) -> Void)?
    /// 明细日志
    var onLog: ((String) -> Void)?
    /// 状态变化（进行中/可开启/错误），用于刷新界面和诊断
    var onStateChange: (() -> Void)?

    private var controller: AVPictureInPictureController?
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var possibleObs: NSKeyValueObservation?
    private var pendingStart = false
    private var startAttempts = 0
    private var wantsPlayback = true
    private var lastDown = "0 B/s"
    private var lastUp = "0 B/s"

    func setup() {
        guard PiPKeepAliveController.isSupported, controller == nil else { return }
        guard let url = Bundle.main.url(forResource: "pip_black", withExtension: "mp4") else {
            lastError = "缺少视频文件 pip_black.mp4"
            onEvent?("画中画初始化失败: 缺少视频文件")
            onStateChange?()
            return
        }
        let item = AVPlayerItem(url: url)
        let queuePlayer = AVQueuePlayer()
        queuePlayer.isMuted = true
        let loop = AVPlayerLooper(player: queuePlayer, templateItem: item)
        player = queuePlayer
        looper = loop
        sourceView.playerLayer.player = queuePlayer

        guard let c = AVPictureInPictureController(playerLayer: sourceView.playerLayer) else {
            lastError = "无法创建画中画控制器"
            onEvent?("画中画初始化失败: 无法创建控制器")
            onStateChange?()
            return
        }
        c.delegate = self
        c.requiresLinearPlayback = true
        // 离开 App 时若画中画还处于"内联播放"状态，允许系统自动弹出画中画
        c.canStartPictureInPictureAutomaticallyFromInline = true

        possibleObs = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
            let possible = change.newValue ?? false
            DispatchQueue.main.async {
                guard let self, self.isPossible != possible else { return }
                self.isPossible = possible
                self.onLog?("可开启=\(possible ? "是" : "否")")
                self.onStateChange?()
                if possible { self.attemptStartIfPending() }
            }
        }
        controller = c
    }

    /// tick 调用：只记录最新网速文本（画面是纯黑循环视频，不含文字；保留接口不改动服务层调用）
    func render(down: String, up: String) {
        lastDown = down
        lastUp = up
    }

    /// 开始/恢复内联播放：系统要求画中画内容处于播放中才允许（自动）弹出画中画
    func ensurePlaying() {
        guard let player, wantsPlayback else { return }
        if player.timeControlStatus != .playing {
            player.play()
        }
    }

    /// 请求开启画中画（目前不在前台调用，保留给实验/回退用）
    func requestStart() {
        guard controller != nil, !isActive else { return }
        pendingStart = true
        startAttempts = 0
        attemptStartIfPending()
    }

    private func attemptStartIfPending() {
        guard pendingStart, let controller, !controller.isPictureInPictureActive else { return }
        guard controller.isPictureInPicturePossible else {
            startAttempts += 1
            if startAttempts > 30 {   // 约 9 秒仍不可开启就放弃
                pendingStart = false
                lastError = "暂时不可开启"
                onEvent?("画中画开启失败: 暂时不可开启")
                onStateChange?()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.attemptStartIfPending()
            }
            return
        }
        pendingStart = false
        prepareAudioSession()
        ensurePlaying()
        controller.startPictureInPicture()
    }

    /// 切后台前调用：提前把音频会话设为 playback 并保持播放，保证系统自动弹出画中画时能正常启动
    func prepareAudioForBackground() {
        prepareAudioSession()
        ensurePlaying()
    }

    /// 画中画要求音频会话为 playback；mixWithOthers 不打断用户正在听的音乐
    private func prepareAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            lastError = "音频会话失败: \(error.localizedDescription)"
        }
    }

    /// 收起画中画但保持内联播放（回前台时用）
    func stop() {
        pendingStart = false
        lastError = ""
        if controller?.isPictureInPictureActive == true {
            controller?.stopPictureInPicture()
        }
    }

    /// 关闭画中画保活开关：收起画中画并停止播放
    func shutdown() {
        wantsPlayback = false
        stop()
        player?.pause()
    }
}

// MARK: - 画中画生命周期

extension PiPKeepAliveController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.lastError = ""
            self.onEvent?("画中画已开启")
            self.onStateChange?()
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.onEvent?("画中画已关闭")
            // 回到内联状态后继续播放，下一次进后台系统才能再次自动弹出
            if self.wantsPlayback { self.ensurePlaying() }
            self.onStateChange?()
        }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        let message = error.localizedDescription
        DispatchQueue.main.async {
            self.lastError = message
            self.onEvent?("画中画开启失败: \(message)")
            self.onStateChange?()
        }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}
