import AppKit
import ShabbyProtocol
import ShabbyTouchpadDomain
import SwiftUI

@MainActor
final class ReceiverController: ObservableObject {
    @Published private(set) var status = ReceiverStatus(phase: .starting)
    @Published private(set) var configurationProblem: String?
    private var server: ReceiverServer?

    init() {
        start()
    }

    var menuBarSymbol: String {
        switch status.phase {
        case .connected:
            return "lock.shield.fill"
        case .waiting:
            return "shield.lefthalf.filled"
        case .error:
            return "exclamationmark.shield.fill"
        case .injectionUnavailable:
            return "hand.raised.slash.fill"
        case .starting:
            return "shield"
        case .stopped:
            return "shield.slash"
        }
    }

    var statusTitle: String {
        if configurationProblem != nil {
            return "配置错误"
        }
        switch status.phase {
        case .stopped:
            return "已停止"
        case .starting:
            return "正在启动"
        case .waiting:
            if let failure = status.injectionAvailability.failure {
                return Self.title(for: failure)
            }
            return status.lastClientError == nil ? "等待客户端认证" : "等待新的客户端认证"
        case .connected:
            return "已连接"
        case .injectionUnavailable(let failure):
            return Self.title(for: failure)
        case .error:
            return "接收端错误"
        }
    }

    var statusDetail: String {
        if let configurationProblem {
            return configurationProblem
        }
        if let failure = status.error {
            switch failure {
            case .configuration(.missing):
                return "未找到接收端凭据，服务未启动。"
            case .configuration(.insecurePermissions):
                return "凭据文件权限过宽，需要仅当前用户可读写。"
            case .configuration(.unreadable):
                return "无法读取接收端凭据文件。"
            case .configuration(.malformed), .configuration(.invalidCredential):
                return "接收端凭据文件无效，请在信任的终端中重新生成。"
            case .listening(let detail):
                return "TCP 监听器启动失败：\(detail)"
            }
        }
        switch status.phase {
        case .starting:
            return "正在准备安全发现与监听端口…"
        case .waiting:
            if let failure = status.injectionAvailability.failure {
                return Self.injectionDetail(failure, waiting: true)
            }
            if let rejected = status.lastClientError {
                return "最近一次客户端认证被拒绝：\(Self.describe(rejected))"
            }
            return "服务正在广播，等待持有匹配密钥的客户端。"
        case .connected:
            return "安全通道已建立，正在注入指针移动、点击与滚动。"
        case .injectionUnavailable(let failure):
            return Self.injectionDetail(failure, waiting: false)
        case .stopped:
            return "接收端已停止，不再接受连接。"
        case .error:
            return "接收端不可用。"
        }
    }

    var needsAccessibilityPermission: Bool {
        if case .unavailable(.permissionDenied) = status.injectionAvailability {
            return true
        }
        return false
    }

    func start() {
        server?.stop()
        server = nil
        configurationProblem = nil
        status = ReceiverStatus(phase: .starting)
        do {
            let credentials = try ReceiverCredentialStore().load()
            guard credentials.activeCredential != nil else {
                throw CredentialLoadError.missing
            }
            let receiver = ReceiverServer(
                credentials: credentials,
                pointerInjector: AccessibilityPointerInjector()
            )
            receiver.onStatusChange = { [weak self] next in
                DispatchQueue.main.async {
                    self?.status = next
                }
            }
            receiver.onLog = { message in
                Self.writeLog("[receiver] \(message)")
            }
            server = receiver
            receiver.start()
        } catch let error as CredentialLoadError {
            let mapped: CredentialLoadError
            switch error {
            case .missing, .insecurePermissions, .unreadable, .malformed, .invalidCredential:
                mapped = error
            }
            configurationProblem = Self.describeConfiguration(mapped)
            status = ReceiverStatus(phase: .error, error: .configuration(mapped))
            Self.writeLog("[receiver] configuration error: \(mapped)")
        } catch {
            configurationProblem = "无法加载接收端配置。"
            status = ReceiverStatus(phase: .error, error: .configuration(.malformed))
            Self.writeLog("[receiver] configuration error")
        }
    }

    func shutdown() {
        server?.stop()
        server = nil
    }

    func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private static func describeConfiguration(_ error: CredentialLoadError) -> String {
        switch error {
        case .missing:
            return "未找到接收端凭据。请先运行部署脚本生成并安装本机配置。"
        case .insecurePermissions:
            return "凭据文件权限过宽。文件必须仅当前用户可读写（0600）。"
        case .unreadable:
            return "无法读取接收端凭据文件。"
        case .malformed, .invalidCredential:
            return "接收端凭据文件无效。请在终端重新运行部署脚本。"
        }
    }

    private static func title(for failure: PointerInjectionFailure) -> String {
        switch failure {
        case .permissionDenied:
            return "需要辅助功能授权"
        case .eventCreationFailed, .systemRejected, .unavailable:
            return "指针注入不可用"
        }
    }

    private static func injectionDetail(_ failure: PointerInjectionFailure, waiting: Bool) -> String {
        let reason: String
        switch failure {
        case .permissionDenied:
            reason = "未获得辅助功能授权。请在“系统设置 → 隐私与安全性 → 辅助功能”中允许 Shabby Touchpad；授权前不会注入任何移动。"
        case .eventCreationFailed:
            reason = "系统无法创建指针事件，未注入任何移动。"
        case .systemRejected:
            reason = "系统拒绝了指针注入，可能正处于安全输入或登录界面；未注入任何移动。"
        case .unavailable(let detail):
            reason = "指针注入不可用：\(detail)"
        }
        return waiting ? reason + " 服务仍在等待客户端认证。" : reason
    }

    static func describe(_ error: SessionError) -> String {
        switch error {
        case .authenticationFailed:
            return "共享密钥不匹配或凭据无效"
        case .integrityFailure:
            return "密文完整性校验失败"
        case .protocolMismatch:
            return "协议或应用层标识不匹配"
        case .unauthenticatedApplicationData:
            return "握手前收到了未认证的数据"
        case .heartbeatTimeout:
            return "心跳超时"
        case .transportClosed:
            return "传输已关闭"
        case .missingCredential(let keyID):
            return keyID.map { "缺少密钥 \($0)" } ?? "缺少匹配密钥"
        default:
            return "会话失败（\(error)）"
        }
    }

    private static func writeLog(_ line: String) {
        if let data = "\(line)\n".data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }
}

struct ReceiverMenuView: View {
    @ObservedObject var controller: ReceiverController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: controller.menuBarSymbol)
                    .foregroundStyle(statusColor)
                Text("Shabby Touchpad")
                    .font(.headline)
                Spacer()
                Text(controller.statusTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
            }
            Text(controller.statusDetail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let advertisement = controller.status.advertisement {
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    detailRow("实际端口", "\(advertisement.port)")
                    detailRow("协议版本", "v\(advertisement.protocolVersion)")
                    detailRow("公开密钥编号", advertisement.keyID.rawValue)
                    detailRow("Bonjour 服务", advertisement.serviceName)
                }
            }
            if let client = controller.status.connectedClient {
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    detailRow("会话", "\(client.tlsVersion) · \(client.cipherSuite)")
                    detailRow("客户端密钥编号", client.keyID.rawValue)
                }
            }
            if controller.needsAccessibilityPermission {
                Divider()
                Button("打开辅助功能设置") {
                    AccessibilityPointerInjector.requestAuthorization()
                    controller.openAccessibilitySettings()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Button("退出 Shabby Touchpad") {
                controller.shutdown()
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(width: 340)
    }

    private var statusColor: Color {
        switch controller.status.phase {
        case .connected:
            return .green
        case .waiting:
            return controller.status.injectionAvailability == .available ? .blue : .orange
        case .error:
            return .red
        case .injectionUnavailable:
            return .orange
        case .starting, .stopped:
            return .secondary
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

@main
struct ShabbyTouchpadMacApp: App {
    @StateObject private var controller = ReceiverController()

    var body: some Scene {
        MenuBarExtra {
            ReceiverMenuView(controller: controller)
        } label: {
            Label("Shabby Touchpad", systemImage: controller.menuBarSymbol)
        }
        .menuBarExtraStyle(.window)
    }
}
