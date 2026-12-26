import ShabbyProtocol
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
    private var client: TouchpadClient?
    private var active = false
    private let credentials: CredentialSet
    private let configurationError: CredentialLoadError?

    init() {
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
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            activate()
        case .inactive, .background:
            deactivate()
        @unknown default:
            deactivate()
        }
    }

    private func activate() {
        if client == nil {
            let discovery = BonjourReceiverDiscovery()
            let newClient = TouchpadClient(
                credentials: credentials,
                configurationError: configurationError,
                discovery: discovery
            )
            newClient.onStateChange = { [weak self] state in
                DispatchQueue.main.async {
                    guard let self, self.active else { return }
                    self.state = state
                }
            }
            newClient.onLog = { message in
                print("[client] \(message)")
            }
            client = newClient
        }
        active = true
        state = .searching
        client?.start()
    }

    private func deactivate() {
        active = false
        client?.stop()
        state = .stopped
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
        switch controller.state {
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

final class TouchCaptureView: UIView {
    var reservedTopHeight: CGFloat = 100 {
        didSet {
            if oldValue != reservedTopHeight {
                setNeedsDisplay()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.035, green: 0.045, blue: 0.07, alpha: 1)
        isMultipleTouchEnabled = true
        accessibilityIdentifier = "touch-surface"
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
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
}

@MainActor
final class TouchpadViewController: UIViewController {
    private let controller: ClientController
    private let touchView = TouchCaptureView()
    private var statusHost: UIHostingController<ConnectionStatusView>?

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
        }
    }
}
