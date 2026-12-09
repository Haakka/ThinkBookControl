import Foundation
import ServiceManagement

enum LoginItemStatusKind: Equatable, Sendable {
    case enabled
    case requiresApproval
    case notRegistered
    case unavailable

    var title: String {
        switch self {
        case .enabled: "已开启登录自启"
        case .requiresApproval: "需在「系统设置 → 登录项」中批准"
        case .notRegistered: "未启用"
        case .unavailable: "仅打包后的 .app 支持登录项"
        }
    }
}

enum LoginItemManager {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var status: LoginItemStatusKind {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .unavailable
        @unknown default: .notRegistered
        }
    }

    static func setEnabled(_ enabled: Bool) throws {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            throw NSError(
                domain: "local.thinkbook.LoginItem",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "直接通过 swift run 启动时无法注册登录项，请使用打包后的 ThinkBook Control.app。"]
            )
        }
        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                try SMAppService.mainApp.unregister()
            }
        }
    }
}
