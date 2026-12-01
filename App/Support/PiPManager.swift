//
//  PiPManager.swift
//  系统画中画（视频通话 VC 路线，对照 CueCard / 粘鼠真机验证做法）。
//  小窗内容由 AVPictureInPictureVideoCallViewController 提供，系统把窗口浮到
//  其他 App 上方；视频通话类 PiP 由系统保活，不需要音频会话托底。
//
//  会话（PromptSession）由本管理器强引用，小窗存活期间不随任何页面销毁。
//

import Foundation
import UIKit
import AVFoundation
import AVKit
import SwiftUI
import Combine

@MainActor
final class PiPManager: NSObject, ObservableObject {

    static let shared = PiPManager()

    @Published private(set) var running = false
    @Published private(set) var starting = false
    @Published var message: String?
    @Published private(set) var supported = AVPictureInPictureController.isPictureInPictureSupported()

    /// 小窗真正起来后的回调（留给页面做后续刷新）
    var onDidStart: (() -> Void)?

    private var controller: AVPictureInPictureController?
    private var contentVC: AVPictureInPictureVideoCallViewController?
    private var hostView: UIView?
    private var hosting: UIHostingController<AnyView>?
    private var session: PromptSession?

    private override init() {}

    // MARK: - 开启

    /// 按浮窗比例换算小窗偏好尺寸
    static func pipSize(for ratio: FloatRatio) -> CGSize {
        switch ratio {
        case .r16_9: return CGSize(width: 640, height: 360)
        case .r9_16: return CGSize(width: 360, height: 640)
        case .r1_1: return CGSize(width: 480, height: 480)
        }
    }

    /// 直接起画中画：构造会话并把提词视图挂进小窗，不经过任何全屏页面。
    func start(script: Script, settings: AppSettings, fontSize: CGFloat, speech: SpeechManager, size: CGSize) {
        guard supported else {
            message = "这台设备或系统版本不支持画中画"; return
        }
        guard !running, !starting else { return }
        guard let window = Self.keyWindow() else {
            message = "找不到 App 窗口，请退回首页再点一次"; return
        }

        // 清掉上一轮残留
        finish()

        let session = PromptSession(script: script, settings: settings, fontSize: fontSize, speech: speech)
        self.session = session

        // 承载视图必须真实挂在窗口层级：不能 hidden、不能零尺寸，
        // 否则 startPictureInPicture() 会静默失败。
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        host.backgroundColor = .clear
        host.alpha = 0.02
        host.isUserInteractionEnabled = false
        window.addSubview(host)
        hostView = host

        let vc = AVPictureInPictureVideoCallViewController()
        vc.preferredContentSize = size
        vc.view.backgroundColor = UIColor(settings.scheme.background)

        let display = PromptTextDisplay(
            viewModel: session.viewModel,
            session: session,
            settings: session.settings,
            fontSize: session.fontSize
        )
        let hc = UIHostingController(rootView: AnyView(display))
        hc.view.backgroundColor = .clear
        vc.addChild(hc)
        hc.view.frame = vc.view.bounds
        hc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        vc.view.addSubview(hc.view)
        hc.didMove(toParent: vc)
        hosting = hc
        contentVC = vc

        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: host,
            contentViewController: vc)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        controller = c

        starting = true
        message = "正在开启画中画…"

        session.start()
        attemptStartPiP(attempt: 3)
    }

    private func attemptStartPiP(attempt: Int) {
        guard let c = controller else { starting = false; return }
        guard !c.isPictureInPictureActive else { starting = false; return }

        guard c.isPictureInPicturePossible else {
            if attempt > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.attemptStartPiP(attempt: attempt - 1)
                }
            } else {
                starting = false
                message = "画中画当前不可用：请确认 设置 → 通用 → 画中画 → 自动开启画中画 已打开"
            }
            return
        }
        c.startPictureInPicture()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            if self.controller?.isPictureInPictureActive == true {
                self.starting = false
            } else if attempt > 1 {
                self.attemptStartPiP(attempt: attempt - 1)
            } else {
                self.starting = false
                self.message = "画中画没启动：请确认 设置 → 通用 → 画中画 → 自动开启画中画 已打开"
            }
        }
    }

    func stop() {
        if let c = controller, c.isPictureInPictureActive {
            c.stopPictureInPicture()
        } else {
            finish()
        }
    }

    private func finish() {
        session?.teardown()
        session = nil
        running = false
        starting = false
        controller?.delegate = nil
        controller = nil
        hosting?.willMove(toParent: nil)
        hosting?.view.removeFromSuperview()
        hosting = nil
        contentVC = nil
        hostView?.removeFromSuperview()
        hostView = nil
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let w = scene?.windows.first(where: { $0.isKeyWindow }) { return w }
        return scene?.windows.first ?? UIApplication.shared.windows.first
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension PiPManager: @preconcurrency AVPictureInPictureControllerDelegate {

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.starting = false
            self.running = true
            self.message = "悬浮中：切到相机或其他 App，小窗会留在上方"
            self.onDidStart?()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            self.starting = false
            self.running = false
            self.finish()
            let e = error as NSError
            self.message = "画中画启动失败（\(e.domain) \(e.code)）：\(e.localizedDescription)"
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
                                    completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
}
