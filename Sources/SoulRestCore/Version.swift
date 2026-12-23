import Foundation

/// 版本号唯一事实源。Info.plist、CLI 与 Windows 打包脚本都从同一个值来。
public enum AppVersion {
    public static let value = "0.1.0"
}

/// bundle identifier；状态目录与 MCP 报告共用。
public enum AppIdentity {
    public static let bundleID = "space.soul.rest"
    public static let shape = "swift"
}
