import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// 画中画视频源的底层视图：AVSampleBufferDisplayLayer 作为画中画画面
final class PiPSourceView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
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

/// 画中画保活（实验）：
/// 用系统标准的"视频画中画"（AVSampleBufferDisplayLayer + AVPictureInPictureController），
/// 每秒喂一帧深色网速条。画中画处于播放状态时系统把 App 当成媒体播放中，进程在后台不会被挂起；
/// 把画中画小窗拖到屏幕边缘，系统会自动把它收成一个带箭头的小耳朵。
/// 前提：Info.plist 的 UIBackgroundModes 含 audio，音频会话为 playback（项目已具备）。
final class PiPKeepAliveController: NSObject {
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    let sourceView = PiPSourceView()
    private(set) var isPossible = false
    private(set) var frameCount = 0
    private(set) var lastError = ""
    var isActive: Bool { controller?.isPictureInPictureActive ?? false }

    /// 关键事件（写进诊断的关键事件时间线）
    var onEvent: ((String) -> Void)?
    /// 明细日志
    var onLog: ((String) -> Void)?
    /// 状态变化（进行中/可开启/错误），用于刷新界面和诊断
    var onStateChange: (() -> Void)?

    private var controller: AVPictureInPictureController?
    private var possibleObs: NSKeyValueObservation?
    private var pendingStart = false
    private var startAttempts = 0
    private var lastDown = "0 B/s"
    private var lastUp = "0 B/s"

    func setup() {
        guard PiPKeepAliveController.isSupported, controller == nil else { return }
        sourceView.displayLayer.videoGravity = .resizeAspect
        render(down: lastDown, up: lastUp)

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: sourceView.displayLayer,
            playbackDelegate: self
        )
        let c = AVPictureInPictureController(contentSource: source)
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

    /// 喂一帧最新网速（tick 调用）
    func render(down: String, up: String) {
        lastDown = down
        lastUp = up
        guard let buffer = PiPFrameRenderer.makeSampleBuffer(down: down, up: up) else { return }
        let renderer = sourceView.displayLayer.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
        }
        renderer.enqueue(buffer)
        frameCount += 1
    }

    /// 请求开启画中画：图层刚挂到界面时 isPictureInPicturePossible 可能还是 false，等它就绪再开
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
            if startAttempts > 30 {   // 约 9 秒仍不可开启就放弃，等回前台/切换再试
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
        controller.startPictureInPicture()
    }

    /// 切后台前调用：提前把音频会话设为 playback，保证系统自动弹出画中画时能正常启动
    func prepareAudioForBackground() {
        prepareAudioSession()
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

    func stop() {
        pendingStart = false
        lastError = ""
        if controller?.isPictureInPictureActive == true {
            controller?.stopPictureInPicture()
        }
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

// MARK: - 播放控制（画面是实时内容，没有暂停和进度）

extension PiPKeepAliveController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        // 无限长的时间范围表示直播内容，画中画不显示进度条
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

// MARK: - 画面渲染

/// 把网速画成一帧"视频"给画中画显示：480×120 深色横条，一行青色小字
enum PiPFrameRenderer {
    static let size = CGSize(width: 480, height: 120)

    private static let textColor = UIColor(red: 0.35, green: 0.9, blue: 0.95, alpha: 1)
    private static let background = UIColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1)

    static func makeSampleBuffer(down: String, up: String) -> CMSampleBuffer? {
        guard let pixelBuffer = makePixelBuffer() else { return nil }
        draw(into: pixelBuffer, down: down, up: up)
        return wrap(pixelBuffer)
    }

    private static func makePixelBuffer() -> CVPixelBuffer? {
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault, Int(size.width), Int(size.height),
            kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer
        )
        return buffer
    }

    private static func draw(into buffer: CVPixelBuffer, down: String, up: String) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }

        // CoreGraphics 原点在左下角，翻转成 UIKit 的左上角再画文字
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        context.setFillColor(background.cgColor)
        context.fill(CGRect(origin: .zero, size: size))

        let text = "↓ \(down)   ↑ \(up)" as NSString
        let inset: CGFloat = 18
        let maxWidth = size.width - inset * 2
        var fontSize: CGFloat = 34
        var attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: textColor,
        ]
        let naturalWidth = text.size(withAttributes: attributes).width
        if naturalWidth > maxWidth {
            fontSize = max(12, fontSize * maxWidth / naturalWidth)
            attributes[.font] = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        }
        let textSize = text.size(withAttributes: attributes)
        text.draw(
            at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2),
            withAttributes: attributes
        )
    }

    private static func wrap(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format
        )
        guard let format else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard let sampleBuffer else { return nil }

        // 不按时间戳排队播放，收到就立刻显示
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sampleBuffer
    }
}
