import Combine
import Foundation

/// 菜单栏 Quick Commit 入口的持久化开关。
///
/// `MenuBarExtra(isInserted:)` 不能直接绑定 `@AppStorage` 的投影值：在 macOS 上
/// SwiftUI 会在场景求值时回写该绑定，触发 `@AppStorage` 失效并形成无限刷新循环。
/// 此存储只在值真正变化时发布变更并写入 UserDefaults，避免空写入反馈到 SwiftUI。
@MainActor
public final class MenuBarQuickCommitStore: ObservableObject {
    public static let defaultsKey = "settings.menuBarQuickCommit"
    public static let shared = MenuBarQuickCommitStore()

    private let defaults: UserDefaults
    @Published public private(set) var isInserted: Bool

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isInserted = Self.storedValue(in: defaults)
    }

    /// 设置菜单栏入口是否显示；值未变化时不触发发布或磁盘写入。
    public func setInserted(_ value: Bool) {
        guard value != isInserted else { return }
        isInserted = value
        defaults.set(value, forKey: Self.defaultsKey)
    }

    /// 外部重置设置后重新读取持久化值。
    public func reload() {
        let value = Self.storedValue(in: defaults)
        guard value != isInserted else { return }
        isInserted = value
    }

    private static func storedValue(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: Self.defaultsKey) as? Bool ?? true
    }
}
