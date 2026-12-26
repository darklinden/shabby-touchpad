import Foundation
import ShabbyProtocol
import ShabbyTouchpadDomain
import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        .landscape
    }
}

@MainActor
final class ClientController: ObservableObject {
    @Published private(set) var state: ClientState = .stopped
    @Published private(set) var preferences: TouchpadPreferences
    var onConnectionLost: (() -> Void)?
    private let session: TouchpadSession
    private let preferencesStore: TouchpadPreferencesStore

    init(preferencesStore: TouchpadPreferencesStore = TouchpadPreferencesStore()) {
        self.preferencesStore = preferencesStore
        let loadedPreferences = preferencesStore.load()
        preferences = loadedPreferences
        let credentials: CredentialSet
        let configurationError: CredentialLoadError?
        do {
            credentials = try PrivateDeploymentBundle.load(from: .main)
            configurationError = nil
        } catch let error as CredentialLoadError {
            credentials = .empty
            configurationError = error
        } catch {
            credentials = .empty
            configurationError = .malformed
        }
        let client = TouchpadClient(
            credentials: credentials,
            configurationError: configurationError,
            discovery: BonjourReceiverDiscovery()
        )
        client.onLog = { message in
            print("[client] \(message)")
        }
        let touchSession = TouchpadSession(client: client, preferences: loadedPreferences)
        session = touchSession
        touchSession.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                guard let self, self.session.state == state else { return }
                if self.state != state {
                    self.state = state
                }
            }
        }
        touchSession.onInputInvalidated = { [weak self] in
            DispatchQueue.main.async {
                self?.onConnectionLost?()
            }
        }
    }

    func handleScenePhase(_ phase: ScenePhase) {
        UIApplication.shared.isIdleTimerDisabled = phase == .active
        switch phase {
        case .active:
            session.handle(.foreground)
        case .inactive, .background:
            session.handle(phase == .background ? .background : .interruption)
        @unknown default:
            session.handle(.interruption)
        }
        publishCurrentState()
    }

    func handleWillTerminate() {
        UIApplication.shared.isIdleTimerDisabled = false
        session.handle(.termination)
        publishCurrentState()
    }

    func handleRotation() {
        session.handle(.rotation)
    }

    func openSettings() {
        session.handle(.openSettings)
    }

    func closeSettings() {
        session.handle(.closeSettings)
    }

    @discardableResult
    func handleTouch(_ samples: [TouchSample]) -> [TouchpadEffect] {
        session.handle(samples)
    }

    @discardableResult
    func advanceTouch(to timestamp: TimeInterval) -> [TouchpadEffect] {
        session.advance(to: timestamp)
    }

    func updateTouchSurface(_ surface: TouchSurface?) {
        session.updateSurface(surface)
    }

    var isTouchInertiaActive: Bool {
        session.isInertiaActive
    }

    var isConnected: Bool {
        if case .connected = state {
            return true
        }
        return false
    }

    func updatePointerSensitivity(_ sensitivity: Double) {
        var updated = preferences
        updated.pointerSensitivity = sensitivity
        updatePreferences(updated)
    }

    func updateNaturalScrolling(_ enabled: Bool) {
        var updated = preferences
        updated.naturalScrolling = enabled
        updatePreferences(updated)
    }

    private func updatePreferences(_ updated: TouchpadPreferences) {
        preferencesStore.save(updated)
        preferences = preferencesStore.load()
        session.updatePreferences(preferences)
    }

    private func publishCurrentState() {
        let current = session.state
        if state != current {
            state = current
        }
    }
}

struct ConnectionStatusView: View {
    @ObservedObject var controller: ClientController

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .accessibilityIdentifier("connection-status")
            Spacer(minLength: 0)
            if case .connected(let receiver, let info) = controller.state {
                Text("\(info.tlsVersion) · v\(info.protocolVersion) · \(receiver.name)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(Capsule().fill(Color.black.opacity(0.46)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        .allowsHitTesting(false)
    }

    private var title: String {
        Self.title(for: controller.state)
    }

    static func title(for state: ClientState) -> String {
        switch state {
        case .stopped:
            return "尚未启动"
        case .notConfigured:
            return "未配置密钥"
        case .searching:
            return "正在查找接收端…"
        case .connecting:
            return "正在认证…"
        case .connected:
            return "已连接"
        case .failed(.credentialMissing):
            return "未找到匹配密钥"
        case .failed(.authenticationFailed(.authenticationFailed)):
            return "认证失败"
        case .failed(.authenticationFailed):
            return "会话认证失败"
        case .failed(.protocolMismatch):
            return "协议不匹配"
        case .failed(.discoveryUnavailable(.permissionDenied)):
            return "需要本地网络权限"
        case .failed(.discoveryUnavailable(.networkUnavailable)):
            return "网络不可用"
        case .failed(.discoveryUnavailable):
            return "网络发现错误"
        case .failed(.configuration):
            return "密钥配置错误"
        }
    }

    private var color: Color {
        switch controller.state {
        case .connected:
            return .green
        case .connecting, .searching:
            return .cyan
        case .failed, .notConfigured:
            return .orange
        case .stopped:
            return .secondary
        }
    }
}

struct SettingsView: View {
    @ObservedObject var controller: ClientController
    let onReturn: () -> Void

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.09, blue: 0.14),
                    Color(red: 0.025, green: 0.032, blue: 0.055)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("触控板设置")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("调整只影响之后的新操作，并自动保存。")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.62))
                    }
                    Spacer(minLength: 8)
                    Button(action: onReturn) {
                        Label("返回触控板", systemImage: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(.white)
                            .background(Capsule().fill(Color(red: 0.16, green: 0.52, blue: 0.4)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("close-settings")
                }

                HStack(alignment: .top, spacing: 14) {
                    feelPanel
                    diagnosticsPanel
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
        }
        .preferredColorScheme(.dark)
    }

    private var feelPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("手感", systemImage: "hand.draw.fill")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(Color(red: 0.48, green: 0.9, blue: 0.76))

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("指针灵敏度")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(String(format: "%.2f×", controller.preferences.pointerSensitivity))
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.48, green: 0.9, blue: 0.76))
                }
                Slider(
                    value: Binding(
                        get: { controller.preferences.pointerSensitivity },
                        set: { controller.updatePointerSensitivity($0) }
                    ),
                    in: TouchpadPreferences.sensitivityRange
                )
                .tint(Color(red: 0.22, green: 0.72, blue: 0.56))
                .accessibilityLabel("指针灵敏度")
                .accessibilityIdentifier("pointer-sensitivity")
                Text("默认 1.00×，居中为原始速度；向左更慢，向右更快。")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
            }

            Divider().overlay(Color.white.opacity(0.12))

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("自然滚动")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(
                        controller.preferences.naturalScrolling
                            ? "已开启：内容随双指同向移动。"
                            : "已关闭：内容与双指移动方向相反。"
                    )
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                }
                Spacer(minLength: 8)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { controller.preferences.naturalScrolling },
                        set: { controller.updateNaturalScrolling($0) }
                    )
                )
                .labelsHidden()
                .tint(Color(red: 0.22, green: 0.72, blue: 0.56))
                .accessibilityLabel("自然滚动")
                .accessibilityIdentifier("natural-scrolling")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    private var diagnosticsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("连接诊断（只读）", systemImage: "waveform.path.ecg")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(Color(red: 0.48, green: 0.78, blue: 1))
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(diagnosticRows.enumerated()), id: \.offset) { _, row in
                        HStack(alignment: .top, spacing: 8) {
                            Text(row.0)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.52))
                                .frame(width: 54, alignment: .leading)
                            Text(row.1)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color.white.opacity(0.9))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .allowsHitTesting(false)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.065))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    private var diagnosticRows: [(String, String)] {
        let status = ConnectionStatusView.title(for: controller.state)
        switch controller.state {
        case .connected(let receiver, let info):
            return [
                ("状态", status),
                ("接收端", receiver.name),
                ("地址", "\(receiver.hostName):\(receiver.port)"),
                ("协议", "v\(info.protocolVersion) · \(info.tlsVersion)"),
                ("密码套件", info.cipherSuite),
                ("密钥编号", info.keyID.rawValue)
            ]
        case .connecting(let receiver):
            return [
                ("状态", status),
                ("接收端", receiver.name),
                ("地址", "\(receiver.hostName):\(receiver.port)"),
                ("协议", "v\(receiver.protocolVersion)"),
                ("密钥编号", receiver.keyID.rawValue)
            ]
        case .failed(let failure):
            return [
                ("状态", status),
                ("详情", Self.describe(failure))
            ]
        case .stopped:
            return [("状态", status), ("详情", "应用未处于活跃前台。")]
        case .notConfigured:
            return [("状态", status), ("详情", "安装包中没有可用的预置凭证。")]
        case .searching:
            return [("状态", status), ("详情", "正在通过 Bonjour 查找已发布的接收端。")]
        }
    }

    private static func describe(_ failure: ClientFailure) -> String {
        switch failure {
        case .credentialMissing(let keyID):
            if let keyID {
                return "预置凭证中没有接收端公布的密钥编号 \(keyID)。"
            }
            return "预置凭证中没有匹配的密钥编号。"
        case .authenticationFailed(.authenticationFailed):
            return "接收端拒绝了预共享密钥认证。"
        case .authenticationFailed(let error):
            return "安全会话失败：\(error)"
        case .protocolMismatch:
            return "协议版本不受支持。"
        case .discoveryUnavailable(.permissionDenied):
            return "缺少本地网络权限。"
        case .discoveryUnavailable(.networkUnavailable):
            return "当前没有可用的本地网络。"
        case .discoveryUnavailable(let error):
            return "Bonjour 发现失败：\(error)"
        case .configuration(let error):
            return "凭证配置错误：\(error)"
        }
    }
}

final class SettingsStatusControl: UIControl {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}

@MainActor
final class DisplayLinkProxy: NSObject {
    weak var owner: TouchpadViewController?

    @objc func step(_ link: CADisplayLink) {
        owner?.displayLinkFired(link)
    }
}

final class TouchCaptureView: UIView {
    var reservedTopHeight: CGFloat = 100 {
        didSet {
            if oldValue != reservedTopHeight {
                setNeedsDisplay()
            }
        }
    }
    var onTouchSamples: (([TouchSample]) -> Void)?
    private var touchIdentifiers: [ObjectIdentifier: TouchIdentifier] = [:]
    private var nextTouchRawValue: UInt64 = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.035, green: 0.045, blue: 0.07, alpha: 1)
        isMultipleTouchEnabled = true
        accessibilityIdentifier = "touch-surface"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        emit(touches, phase: .began)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        emit(touches, phase: .moved)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        emit(touches, phase: .ended)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        emit(touches, phase: .cancelled)
    }

    func resetTracking() {
        touchIdentifiers.removeAll()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        point.y >= reservedTopHeight
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event) else { return nil }
        return super.hitTest(point, with: event)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let colors = [
            UIColor(red: 0.075, green: 0.095, blue: 0.15, alpha: 1).cgColor,
            UIColor(red: 0.025, green: 0.032, blue: 0.055, alpha: 1).cgColor
        ] as CFArray
        let locations: [CGFloat] = [0, 1]
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: bounds.midX, y: 0),
                end: CGPoint(x: bounds.midX, y: bounds.height),
                options: []
            )
        }
        let grid = UIBezierPath()
        let step: CGFloat = 72
        var y: CGFloat = reservedTopHeight + step
        while y < bounds.height {
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: bounds.width, y: y))
            y += step
        }
        UIColor.white.withAlphaComponent(0.025).setStroke()
        grid.lineWidth = 0.5
        grid.stroke()
    }

    private func emit(_ touches: Set<UITouch>, phase: TouchPhase) {
        var samples: [TouchSample] = []
        for touch in touches {
            let key = ObjectIdentifier(touch)
            let identifier: TouchIdentifier
            if let existing = touchIdentifiers[key] {
                identifier = existing
            } else if phase == .began {
                identifier = TouchIdentifier(rawValue: nextTouchRawValue)
                nextTouchRawValue &+= 1
                touchIdentifiers[key] = identifier
            } else {
                continue
            }
            let location = touch.location(in: self)
            samples.append(
                TouchSample(
                    identifier: identifier,
                    phase: phase,
                    location: TouchPoint(x: Double(location.x), y: Double(location.y)),
                    timestamp: touch.timestamp
                )
            )
            if phase == .ended || phase == .cancelled {
                touchIdentifiers.removeValue(forKey: key)
            }
        }
        guard !samples.isEmpty else { return }
        onTouchSamples?(samples.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            return lhs.identifier.rawValue < rhs.identifier.rawValue
        })
    }
}

@MainActor
final class TouchpadViewController: UIViewController {
    private let controller: ClientController
    private let touchView = TouchCaptureView()
    private var statusHost: UIHostingController<ConnectionStatusView>?
    private let statusControl = SettingsStatusControl()
    private var settingsHost: UIHostingController<SettingsView>?
    private var isSettingsOpen = false
    private var displayLink: CADisplayLink?
    private let displayLinkProxy = DisplayLinkProxy()
    private let dragFeedback = UIImpactFeedbackGenerator(style: .medium)

    init(controller: ClientController) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.025, green: 0.032, blue: 0.055, alpha: 1)
        touchView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(touchView)
        NSLayoutConstraint.activate([
            touchView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            touchView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            touchView.topAnchor.constraint(equalTo: view.topAnchor),
            touchView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        touchView.onTouchSamples = { [weak self] samples in
            self?.handle(samples)
        }
        controller.onConnectionLost = { [weak self] in
            self?.resetTouchTracking()
        }
        let host = UIHostingController(rootView: ConnectionStatusView(controller: controller))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.isUserInteractionEnabled = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            host.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            host.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            host.view.heightAnchor.constraint(equalToConstant: 24)
        ])
        host.didMove(toParent: self)
        statusHost = host
        statusControl.translatesAutoresizingMaskIntoConstraints = false
        statusControl.backgroundColor = .clear
        statusControl.isAccessibilityElement = true
        statusControl.accessibilityTraits = [.button]
        statusControl.accessibilityLabel = "打开设置"
        statusControl.accessibilityIdentifier = "open-settings"
        statusControl.onActivate = { [weak self] in
            self?.openSettings()
        }
        view.addSubview(statusControl)
        NSLayoutConstraint.activate([
            statusControl.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            statusControl.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            statusControl.topAnchor.constraint(equalTo: host.view.topAnchor),
            statusControl.bottomAnchor.constraint(equalTo: host.view.bottomAnchor)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(statusTapped))
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(statusHeld(_:)))
        longPress.minimumPressDuration = 0.4
        longPress.allowableMovement = 18
        tap.require(toFail: longPress)
        statusControl.addGestureRecognizer(tap)
        statusControl.addGestureRecognizer(longPress)
        displayLinkProxy.owner = self
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let surface = try? TouchSurface(
            width: Double(view.bounds.width),
            height: Double(view.bounds.height)
        ) else {
            return
        }
        controller.updateTouchSurface(surface)
    }

    private func handle(_ samples: [TouchSample]) {
        guard !isSettingsOpen else {
            stopInertiaFrames()
            return
        }
        let effects = controller.handleTouch(samples)
        if effects.contains(.dragStarted) {
            dragFeedback.impactOccurred()
        }
        if controller.isTouchInertiaActive {
            startInertiaFrames()
        } else {
            stopInertiaFrames()
        }
    }

    private func resetTouchTracking() {
        touchView.resetTracking()
        stopInertiaFrames()
    }

    @objc private func statusTapped() {
        openSettings()
    }

    @objc private func statusHeld(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        openSettings()
    }

    private func openSettings() {
        guard !isSettingsOpen else { return }
        isSettingsOpen = true
        controller.openSettings()
        stopInertiaFrames()
        touchView.resetTracking()
        touchView.isUserInteractionEnabled = false
        statusControl.isEnabled = false
        let host = UIHostingController(
            rootView: SettingsView(controller: controller) { [weak self] in
                self?.closeSettings()
            }
        )
        host.view.backgroundColor = UIColor(red: 0.025, green: 0.032, blue: 0.055, alpha: 1)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
        settingsHost = host
    }

    private func closeSettings() {
        guard isSettingsOpen else { return }
        isSettingsOpen = false
        if let host = settingsHost {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            settingsHost = nil
        }
        controller.closeSettings()
        touchView.resetTracking()
        touchView.isUserInteractionEnabled = true
        statusControl.isEnabled = true
    }

    private func startInertiaFrames() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: displayLinkProxy, selector: #selector(DisplayLinkProxy.step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopInertiaFrames() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func displayLinkFired(_ link: CADisplayLink) {
        guard !isSettingsOpen else {
            stopInertiaFrames()
            return
        }
        controller.advanceTouch(to: link.timestamp)
        if !controller.isTouchInertiaActive {
            stopInertiaFrames()
        }
    }

    override func viewWillTransition(
        to size: CGSize,
        with coordinator: UIViewControllerTransitionCoordinator
    ) {
        controller.handleRotation()
        stopInertiaFrames()
        super.viewWillTransition(to: size, with: coordinator)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopInertiaFrames()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        touchView.reservedTopHeight = view.safeAreaInsets.top + 32
    }

    override var prefersStatusBarHidden: Bool {
        true
    }

    override var prefersHomeIndicatorAutoHidden: Bool {
        true
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        .landscape
    }
}

struct TouchpadRootView: UIViewControllerRepresentable {
    let controller: ClientController

    func makeUIViewController(context: Context) -> TouchpadViewController {
        TouchpadViewController(controller: controller)
    }

    func updateUIViewController(_ uiViewController: TouchpadViewController, context: Context) {}
}

@main
struct ShabbyTouchpadIOSApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var controller = ClientController()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TouchpadRootView(controller: controller)
                .ignoresSafeArea()
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .defersSystemGestures(on: .all)
                .onAppear {
                    controller.handleScenePhase(scenePhase)
                }
                .onChange(of: scenePhase) { _, phase in
                    controller.handleScenePhase(phase)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                    controller.handleWillTerminate()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                    controller.handleScenePhase(.inactive)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    controller.handleScenePhase(.background)
                }
        }
    }
}
