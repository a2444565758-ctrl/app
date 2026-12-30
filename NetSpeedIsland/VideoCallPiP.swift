import AVFoundation
import AVKit
import ObjectiveC
import SwiftUI
import UIKit

/// 画中画内联源视图（透明，必须挂在界面视图树上，系统才能从它自动弹出画中画）
final class PiPSourceView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 把同一个 PiPSourceView 放进 SwiftUI 作为预览卡片；必须始终是同一个视图实例
struct PiPSourcePreview: UIViewRepresentable {
    let view: PiPSourceView

    func makeUIView(context: Context) -> PiPSourceView { view }

    func updateUIView(_ uiView: PiPSourceView, context: Context) {}
}

/// 运行时私有适配（仅个人自签实验用，参考 GlobalRefresh-PiP 的做法，非 Apple 公开 API）：
/// 1. 构造时劫持 `AVPictureInPicturePlatformAdapter` 的 `_proxyControlsStyle` 让它返回 5（隐藏画中画控件/关闭按钮），
///    启动后再对 `pegasusProxy` 调一次 `setControlsStyle:animated:withCompletionHandler:` 让代理缓存生效；
/// 2. 启动前给 adapter 类挂上 `pictureInPictureProxyContentType:`（只对本 adapter 返回配置值），
///    启动约 1 秒后通过 `updatePlaybackStateUsingBlock:` 把 `playbackState.contentType` 从 4 改成 6（画中画并存类型）。
/// 这些内部类名、方法名、编码字符串都可能随 iOS 版本改变；失败只记录日志，不影响主流程。
final class PiPPrivateBridge {
    static let hiddenControlsStyle = 5

    private static var hiddenKey: UInt8 = 0
    private static var configKey: UInt8 = 0
    private static var hiddenInstalled: Set<ObjectIdentifier> = []
    private static var providerInstalled: Set<ObjectIdentifier> = []
    private static var construction: ConstructionCapture?

    private typealias Getter = @convention(c) (AnyObject, Selector) -> Int
    private typealias IntegerSetter = @convention(c) (AnyObject, Selector, Int) -> Void
    private typealias ObjectGetter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias RespondsGetter = @convention(c) (AnyObject, Selector, Selector) -> Bool
    private typealias StateMutation = @convention(block) (AnyObject) -> Void
    private typealias StateUpdater = @convention(c) (AnyObject, Selector, StateMutation) -> Void

    final class ConstructionCapture {
        var adapter: NSObject?
        var hits = 0
    }

    final class CoexistenceConfig: NSObject {
        weak var proxy: NSObject?
        private let lock = NSLock()
        private var requestedType = 4

        init(proxy: NSObject) {
            self.proxy = proxy
        }

        var providedType: Int {
            lock.lock()
            defer { lock.unlock() }
            return requestedType
        }

        func setRequestedType(_ value: Int) {
            lock.lock()
            requestedType = value
            lock.unlock()
        }

        func matches(_ candidate: NSObject?) -> Bool {
            guard let candidate else { return false }
            return candidate === proxy
        }
    }

    // MARK: - 控件隐藏：构造时捕获 adapter

    static func makeHiddenController(source: AVPictureInPictureController.ContentSource) -> AVPictureInPictureController? {
        precondition(Thread.isMainThread)
        guard let adapterClass = NSClassFromString("AVPictureInPicturePlatformAdapter") else { return nil }
        let key = ObjectIdentifier(adapterClass)
        if !hiddenInstalled.contains(key) {
            let selector = NSSelectorFromString("_proxyControlsStyle")
            guard let method = class_getInstanceMethod(adapterClass, selector),
                  method_getNumberOfArguments(method) == 2 else { return nil }
            let ret = method_copyReturnType(method)
            defer { free(ret) }
            guard String(cString: ret) == "q" else { return nil }
            let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
            let block: @convention(block) (AnyObject) -> Int = { object in
                guard let target = object as? NSObject else { return original(object, selector) }
                if objc_getAssociatedObject(target, &hiddenKey) != nil { return hiddenControlsStyle }
                if Thread.isMainThread, let capture = construction {
                    if capture.adapter == nil {
                        capture.adapter = target
                        objc_setAssociatedObject(target, &hiddenKey, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    }
                    if capture.adapter === target {
                        capture.hits += 1
                        return hiddenControlsStyle
                    }
                }
                return original(object, selector)
            }
            let replacement = imp_implementationWithBlock(block)
            if !class_addMethod(adapterClass, selector, replacement, method_getTypeEncoding(method)) {
                method_setImplementation(method, replacement)
            }
            hiddenInstalled.insert(key)
        }

        let capture = ConstructionCapture()
        construction = capture
        let controller = AVPictureInPictureController(contentSource: source)
        construction = nil
        guard capture.adapter != nil else { return nil }
        return controller
    }

    // MARK: - 并存准备（启动前）

    static func prepareCoexistence(controller: AVPictureInPictureController) -> String {
        guard Thread.isMainThread else { return "并存预置=非主线程" }
        guard let adapter = object(controller, "platformAdapter") else { return "并存预置=否(无adapter)" }
        guard let proxy = object(adapter, "pegasusProxy") else { return "并存预置=否(无proxy)" }
        guard let expected = NSClassFromString("PGPictureInPictureProxy"), proxy.isKind(of: expected) else {
            return "并存预置=否(proxy类型不符)"
        }
        let readback = contentType(of: proxy).map(String.init) ?? "?"
        let config = CoexistenceConfig(proxy: proxy)
        config.setRequestedType(4)
        let base = object_getClass(adapter)
        guard let base else { return "并存预置=否(无类)" }
        guard addScopedProvider(to: base) else { return "并存预置=否(挂提供者失败)" }
        objc_setAssociatedObject(adapter, &configKey, config, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return "并存预置=是(类型=\(readback))"
    }

    private static func addScopedProvider(to base: AnyClass) -> Bool {
        let key = ObjectIdentifier(base)
        if providerInstalled.contains(key) { return true }
        let providerSelector = NSSelectorFromString("pictureInPictureProxyContentType:")
        if class_getInstanceMethod(base, providerSelector) != nil { return false }
        let respondsSelector = NSSelectorFromString("respondsToSelector:")
        guard let responds = class_getInstanceMethod(base, respondsSelector),
              let encoding = method_getTypeEncoding(responds) else { return false }
        let originalResponds = unsafeBitCast(method_getImplementation(responds), to: RespondsGetter.self)
        let responseBlock: @convention(block) (AnyObject, Selector) -> Bool = { object, selector in
            if selector == providerSelector {
                return objc_getAssociatedObject(object, &configKey) != nil
            }
            return originalResponds(object, respondsSelector, selector)
        }
        let providerBlock: @convention(block) (AnyObject, AnyObject?) -> Int = { object, queried in
            if let config = objc_getAssociatedObject(object, &configKey) as? CoexistenceConfig,
               config.matches(queried as? NSObject) {
                return config.providedType
            }
            return 4
        }
        let providerIMP = imp_implementationWithBlock(providerBlock)
        let responseIMP = imp_implementationWithBlock(responseBlock)
        guard class_addMethod(base, providerSelector, providerIMP, "q@:@") else {
            imp_removeBlock(providerIMP)
            imp_removeBlock(responseIMP)
            return false
        }
        class_replaceMethod(base, respondsSelector, responseIMP, encoding)
        providerInstalled.insert(key)
        return true
    }

    // MARK: - 启动后：维持控件隐藏并把 contentType 改为 6

    static func applyPostStart(controller: AVPictureInPictureController) -> String {
        guard Thread.isMainThread else { return "并存写入=非主线程" }
        guard controller.isPictureInPictureActive else { return "并存写入=未激活" }
        guard let adapter = object(controller, "platformAdapter") else { return "并存写入=否(无adapter)" }
        guard let proxy = object(adapter, "pegasusProxy") else { return "并存写入=否(无proxy)" }

        // 1) 让代理缓存"隐藏控件"样式（_proxyControlsStyle 已由关联对象返回 5）
        objc_setAssociatedObject(adapter, &hiddenKey, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let styleSel = NSSelectorFromString("setControlsStyle:animated:withCompletionHandler:")
        var styleNote = "样式未写入"
        if let proxyClass = object_getClass(proxy),
           let m = class_getInstanceMethod(proxyClass, styleSel),
           method_getNumberOfArguments(m) == 5,
           let a3 = method_copyArgumentType(m, 3) {
            let type3 = String(cString: a3)
            free(a3)
            let imp = method_getImplementation(m)
            if type3 == "B" {
                typealias SetterB = @convention(c) (AnyObject, Selector, Int, Bool, AnyObject?) -> Void
                unsafeBitCast(imp, to: SetterB.self)(proxy, styleSel, hiddenControlsStyle, false, nil)
                styleNote = "样式写入"
            } else if type3 == "c" || type3 == "C" {
                typealias SetterC = @convention(c) (AnyObject, Selector, Int, Int8, AnyObject?) -> Void
                unsafeBitCast(imp, to: SetterC.self)(proxy, styleSel, hiddenControlsStyle, 0, nil)
                styleNote = "样式写入"
            }
        }

        // 2) 4 → 6
        guard let config = objc_getAssociatedObject(adapter, &configKey) as? CoexistenceConfig,
              let proxyClass = object_getClass(proxy) else {
            return "\(styleNote) 类型=未预置"
        }
        let updateSel = NSSelectorFromString("updatePlaybackStateUsingBlock:")
        guard let updateMethod = class_getInstanceMethod(proxyClass, updateSel),
              let state = object(proxy, "playbackState"),
              let stateClass = object_getClass(state) else {
            return "\(styleNote) 类型=无更新接口"
        }
        let setTypeSel = NSSelectorFromString("setContentType:")
        guard let setTypeMethod = class_getInstanceMethod(stateClass, setTypeSel) else {
            return "\(styleNote) 类型=无setter"
        }
        let setterIMP = unsafeBitCast(method_getImplementation(setTypeMethod), to: IntegerSetter.self)
        let mutation: StateMutation = { currentState in
            guard let currentClass = object_getClass(currentState), currentClass === stateClass,
                  config.matches(proxy) else { return }
            setterIMP(currentState, setTypeSel, 6)
            config.setRequestedType(6)
        }
        unsafeBitCast(method_getImplementation(updateMethod), to: StateUpdater.self)(proxy, updateSel, mutation)
        let after = contentType(of: proxy).map(String.init) ?? "?"
        return "\(styleNote) 类型读回=\(after)"
    }

    // MARK: - 运行时工具

    static func object(_ owner: NSObject, _ name: String) -> NSObject? {
        let selector = NSSelectorFromString(name)
        guard let type = object_getClass(owner),
              let method = class_getInstanceMethod(type, selector) else { return nil }
        let ret = method_copyReturnType(method)
        defer { free(ret) }
        guard String(cString: ret) == "@" else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: ObjectGetter.self)(owner, selector)?
            .takeUnretainedValue() as? NSObject
    }

    static func contentType(of proxy: NSObject) -> Int? {
        guard let state = object(proxy, "playbackState"),
              let stateClass = object_getClass(state) else { return nil }
        let selector = NSSelectorFromString("contentType")
        guard let method = class_getInstanceMethod(stateClass, selector) else { return nil }
        let ret = method_copyReturnType(method)
        defer { free(ret) }
        guard String(cString: ret) == "q" else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(state, selector)
    }
}

/// 画中画保活（实验：VideoCall 0.1pt + 私有并存适配）：
/// 用 AVPictureInPictureVideoCallViewController + preferredContentSize(300 x 0.1pt) 做成不可见的 VideoCall 画中画，
/// 构造时隐藏其控件，启动约 1 秒后把内部 contentType 从 4 改成 6（画中画并存类型），
/// 目的：验证这样是否不再挤掉本 App 的灵动岛实时活动。
final class VideoCallPiPKeepAliveController: NSObject {
    static var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    let sourceView = PiPSourceView()
    private(set) var isPossible = false
    /// 悬浮小窗里的网速文字标签
    private var speedLabel: UILabel?
    /// 胶囊主体与它的高度约束（用于隐藏态只画 1pt 细线）
    private weak var pillView: UIView?
    private var pillHeightConstraint: NSLayoutConstraint?
    /// 第二画中画触发源视图（模拟其他 App 自动弹出视频小窗，触发系统并存状态）
    let triggerSourceView = PiPSourceView()
    private var triggerController: AVPictureInPictureController?
    private var triggerVC: AVPictureInPictureVideoCallViewController?
    private var triggerAttempts = 0
    private var burstScheduled = false
    private(set) var lastError = ""
    private(set) var privateNote = "未启动"
    var isActive: Bool { controller?.isPictureInPictureActive ?? false }

    /// 关键事件（写进诊断的关键事件时间线）
    var onEvent: ((String) -> Void)?
    /// 明细日志
    var onLog: ((String) -> Void)?
    /// 状态变化，用于刷新界面和诊断
    var onStateChange: (() -> Void)?

    private var controller: AVPictureInPictureController?
    private var contentController: AVPictureInPictureVideoCallViewController?
    private var possibleObs: NSKeyValueObservation?
    private var pendingStart = false
    private var startAttempts = 0
    private var followUpWork: DispatchWorkItem?
    private var prepared = false
    // 开关状态：开着就一直让画中画常驻（照 GlobalRefresh 的实测行为，回前台不关）
    private var wanted = false
    // 意外被系统关闭 / 开启失败后的自动恢复
    private var recoveryAttempts = 0
    private var recoveryWork: DispatchWorkItem?
    // 悬浮小窗高度：默认 36pt 胶囊；并存触发成功后自动缩到 1pt（几乎看不见，但会话仍在）
    private static let normalHeight: CGFloat = 36
    private static let hiddenHeight: CGFloat = 1
    private(set) var floatHeight: CGFloat = VideoCallPiPKeepAliveController.normalHeight

    func setup() {
        guard Self.isSupported, controller == nil else { return }
        let vc = AVPictureInPictureVideoCallViewController()
        vc.preferredContentSize = CGSize(width: 132, height: Self.normalHeight)
        vc.view.backgroundColor = .clear
        vc.view.isOpaque = false
        vc.view.clipsToBounds = true
        configureFloatingContent(in: vc.view)
        contentController = vc

        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: sourceView,
            contentViewController: vc
        )
        guard let c = PiPPrivateBridge.makeHiddenController(source: source) else {
            lastError = "私有控件隐藏不可用(创建失败)"
            privateNote = "私有类不可用"
            onEvent?("画中画初始化失败: 私有适配不可用")
            onStateChange?()
            return
        }
        c.delegate = self
        c.requiresLinearPlayback = true
        // 离开 App 时若画中画还处于"内联"状态，允许系统自动弹出
        c.canStartPictureInPictureAutomaticallyFromInline = true

        possibleObs = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, change in
            let possible = change.newValue ?? false
            DispatchQueue.main.async {
                guard let self, self.isPossible != possible else { return }
                self.isPossible = possible
                self.onLog?("可开启=\(possible ? "是" : "否")")
                self.onStateChange?()
                if possible {
                    self.prepareCoexistenceIfNeeded()
                    self.attemptStartIfPending()
                }
            }
        }
        controller = c
    }

    /// 开关：开启 = 预置并存适配并立刻启动画中画（之后全程常驻）；关闭 = 停止
    func setWanted(_ on: Bool) {
        wanted = on
        if on {
            recoveryAttempts = 0
            // 每次手动开启都先恢复成正常 36pt 胶囊，方便拖到屏幕边缘
            applyFloatHeight(Self.normalHeight, log: false)
            prepareForBackground()
            if !isActive { requestStart() }
        } else {
            stop()
        }
    }

    /// 调整悬浮小窗高度：改 preferredContentSize，系统会实时缩放窗口
    /// （系统画中画窗口自带浅灰底色，透明不了，所以隐藏态就是真正的 1pt 细线）
    private func applyFloatHeight(_ height: CGFloat, log: Bool = true) {
        guard let vc = contentController else { return }
        floatHeight = height
        vc.preferredContentSize = CGSize(width: 132, height: height)
        pillHeightConstraint?.constant = height
        pillView?.layer.cornerRadius = min(18, height / 2)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        if log {
            let text = "主小窗高度 = \(Int(height))pt"
            onLog?(text)
            onEvent?(text)
        }
    }

    /// 是否处于 1pt 隐藏态
    var isFloatHidden: Bool { floatHeight < 2 }

    /// 主页按钮：展开成 36pt 胶囊，方便拖到屏幕边缘，并重新开始等待第二小窗触发
    func showFloating() {
        guard wanted else { return }
        applyFloatHeight(Self.normalHeight)
        burstScheduled = false
        if isActive { scheduleCoexistenceBurst() }
        onStateChange?()
    }

    /// 主页按钮：缩回 1pt 隐藏
    func hideFloating() {
        guard wanted else { return }
        applyFloatHeight(Self.hiddenHeight)
        onStateChange?()
    }

    /// 前后台切换时调用：只要开关开着，就保证画中画还活着（意外被关掉则重启）
    func ensureActive() {
        guard wanted else { return }
        prepareForBackground()
        if !isActive { requestStart() }
    }

    /// 悬浮小窗内容：深色圆角胶囊 + 青色下行网速小字
    private func configureFloatingContent(in host: UIView) {
        let pill = UIView()
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1)
        pill.layer.cornerRadius = 18
        pill.layer.cornerCurve = .continuous
        pill.clipsToBounds = true
        host.addSubview(pill)

        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = "↓ —"
        label.font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        label.textColor = UIColor(red: 0.35, green: 0.85, blue: 0.95, alpha: 1)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.lineBreakMode = .byClipping
        pill.addSubview(label)

        let pillHeight = pill.heightAnchor.constraint(equalToConstant: Self.normalHeight)
        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            pill.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            pillHeight,
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: pill.centerYAnchor)
        ])
        pillView = pill
        pillHeightConstraint = pillHeight
        speedLabel = label
    }

    /// 更新悬浮小窗里的下行网速文字（compact 文本，如 0 / 500K / 12.3M）
    func updateSpeed(_ text: String) {
        if Thread.isMainThread {
            speedLabel?.text = "↓ \(text)"
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.speedLabel?.text = "↓ \(text)"
            }
        }
    }

    /// 开启开关 / 恢复时调用：预置私有并存适配（必须在画中画启动之前）
    func prepareForBackground() {
        prepareAudioSession()
        prepareCoexistenceIfNeeded()
    }

    /// 预置私有并存适配（幂等；失败会在下次可开启/切后台时重试）
    private func prepareCoexistenceIfNeeded() {
        guard !prepared, let c = controller else { return }
        let note = PiPPrivateBridge.prepareCoexistence(controller: c)
        prepared = note.hasPrefix("并存预置=是")
        privateNote = note
        onLog?("并存预置: \(note)")
        onEvent?("画中画并存预置: \(note)")
        onStateChange?()
    }

    /// 兼容旧调用名（切后台前调用）
    func prepareAudioForBackground() {
        prepareAudioSession()
        prepareCoexistenceIfNeeded()
    }

    private func prepareAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            lastError = "音频会话失败: \(error.localizedDescription)"
        }
    }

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
            if startAttempts > 30 {
                pendingStart = false
                lastError = "暂时不可开启"
                onEvent?("画中画开启失败: 暂时不可开启")
                onStateChange?()
                scheduleRecovery("暂时不可开启")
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

    func stop() {
        wanted = false
        pendingStart = false
        recoveryWork?.cancel()
        recoveryWork = nil
        followUpWork?.cancel()
        followUpWork = nil
        burstScheduled = false
        if let trigger = triggerController {
            if trigger.isPictureInPictureActive { trigger.stopPictureInPicture() }
            triggerController = nil
            triggerVC = nil
        }
        if controller?.isPictureInPictureActive == true {
            controller?.stopPictureInPicture()
        }
    }

    func shutdown() {
        stop()
        prepared = false
        recoveryAttempts = 0
        privateNote = "未启动"
        lastError = ""
    }

    /// 被系统关掉或启动失败后的自动重启（最多 5 次，每次间隔 2 秒）
    private func scheduleRecovery(_ reason: String) {
        guard wanted, recoveryAttempts < 5, !isActive else { return }
        recoveryAttempts += 1
        onLog?("画中画恢复重试 #\(recoveryAttempts): \(reason)")
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.wanted, !self.isActive else { return }
            self.prepareCoexistenceIfNeeded()
            self.requestStart()
        }
        recoveryWork?.cancel()
        recoveryWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
    }

    private func schedulePostStartTransition() {
        followUpWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let c = self.controller, c.isPictureInPictureActive else { return }
            let note = PiPPrivateBridge.applyPostStart(controller: c)
            self.privateNote = note
            self.onLog?("启动后并存处理: \(note)")
            self.onEvent?("画中画并存处理: \(note)")
            self.onStateChange?()
            self.scheduleCoexistenceBurst()
            // 若读回不是 6，2.5 秒后再补一次（最多一次）
            if !note.contains("读回=6") {
                let retry = DispatchWorkItem { [weak self] in
                    guard let self, let c = self.controller, c.isPictureInPictureActive else { return }
                    let again = PiPPrivateBridge.applyPostStart(controller: c)
                    self.privateNote = again
                    self.onLog?("补写并存: \(again)")
                    self.onEvent?("画中画并存处理(补写): \(again)")
                    self.onStateChange?()
                }
                self.followUpWork = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: retry)
            }
        }
        followUpWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }

    // MARK: - 并存触发（实验）：短暂起一个第二画中画，模拟其他 App 切后台自动弹出的视频小窗

    private func scheduleCoexistenceBurst() {
        guard !burstScheduled else { return }
        burstScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.startBurstAttempt()
        }
    }

    private func startBurstAttempt() {
        guard wanted, isActive, triggerController == nil else { return }
        let vc = AVPictureInPictureVideoCallViewController()
        vc.preferredContentSize = CGSize(width: 88, height: 32)
        vc.view.backgroundColor = .clear
        vc.view.isOpaque = false
        triggerVC = vc
        let source = AVPictureInPictureController.ContentSource(activeVideoCallSourceView: triggerSourceView, contentViewController: vc)
        guard let c = PiPPrivateBridge.makeHiddenController(source: source) else {
            onLog?("并存触发小窗: 创建失败")
            triggerVC = nil
            return
        }
        c.requiresLinearPlayback = true
        triggerController = c
        triggerAttempts = 0
        onLog?("并存触发小窗: 准备启动")
        attemptBurstStart()
    }

    private func attemptBurstStart() {
        guard let c = triggerController else { return }
        if c.isPictureInPictureActive {
            onLog?("并存触发小窗: 已开启")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, let tc = self.triggerController else { return }
                tc.stopPictureInPicture()
                self.triggerController = nil
                self.triggerVC = nil
                self.onLog?("并存触发小窗: 已关闭")
                // 触发完成：主小窗自动缩到 1pt 隐藏，不再挡视线（会话仍保持活跃）
                self.applyFloatHeight(Self.hiddenHeight)
            }
            return
        }
        triggerAttempts += 1
        if triggerAttempts > 120 {
            triggerController = nil
            triggerVC = nil
            onLog?("并存触发小窗: 不可开启，已放弃")
            return
        }
        if c.isPictureInPicturePossible {
            c.startPictureInPicture()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.attemptBurstStart()
        }
    }
}

// MARK: - 画中画生命周期

extension VideoCallPiPKeepAliveController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.lastError = ""
            self.recoveryAttempts = 0
            self.recoveryWork?.cancel()
            self.recoveryWork = nil
            self.onEvent?("画中画已开启")
            self.onStateChange?()
            self.burstScheduled = false
            self.schedulePostStartTransition()
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        DispatchQueue.main.async {
            self.followUpWork?.cancel()
            self.followUpWork = nil
            self.prepared = false
            self.onEvent?("画中画已关闭")
            self.onStateChange?()
            // 开关还开着却被关掉（系统回收/冲突/手动叉掉）→ 自动重启
            self.scheduleRecovery("被系统关闭")
        }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        let message = error.localizedDescription
        DispatchQueue.main.async {
            self.lastError = message
            self.pendingStart = false
            self.onEvent?("画中画开启失败: \(message)")
            self.onStateChange?()
            self.scheduleRecovery("开启失败")
        }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}
