import Foundation

/// Tiny assertion harness used because XCTest / Swift Testing are unavailable in a
/// Command Line Tools-only setup.
public final class Checker {
    public struct Failure {
        public let group: String
        public let name: String
        public let detail: String
    }

    public private(set) var passed = 0
    public private(set) var failures: [Failure] = []
    private var currentGroup = "default"

    private let green = "\u{001B}[32m"
    private let red = "\u{001B}[31m"
    private let yellow = "\u{001B}[33m"
    private let reset = "\u{001B}[0m"

    public init() {}

    /// Runs a named group of checks and captures thrown errors as failures.
    public func run(_ group: String, _ body: () async throws -> Void) async {
        currentGroup = group
        do {
            try await body()
        } catch {
            recordFailure(name: "<group>", detail: "未捕获错误：\(error)")
        }
    }

    public func check(_ name: String, _ condition: @autoclosure () throws -> Bool) {
        do {
            if try condition() {
                passed += 1
            } else {
                recordFailure(name: name, detail: "条件为 false")
            }
        } catch {
            recordFailure(name: name, detail: "求值抛错：\(error)")
        }
    }

    public func equal<T: Equatable>(
        _ name: String,
        _ lhs: @autoclosure () throws -> T,
        _ rhs: @autoclosure () throws -> T
    ) {
        do {
            let left = try lhs()
            let right = try rhs()
            if left == right {
                passed += 1
            } else {
                recordFailure(name: name, detail: "期望 \(right)，实际 \(left)")
            }
        } catch {
            recordFailure(name: name, detail: "求值抛错：\(error)")
        }
    }

    public func notEqual<T: Equatable>(
        _ name: String,
        _ lhs: @autoclosure () throws -> T,
        _ rhs: @autoclosure () throws -> T
    ) {
        do {
            if try lhs() != rhs() {
                passed += 1
            } else {
                recordFailure(name: name, detail: "期望不等于 \(try rhs())")
            }
        } catch {
            recordFailure(name: name, detail: "求值抛错：\(error)")
        }
    }

    public func expectThrows<T>(
        _ name: String,
        _ body: () async throws -> T,
        matching: (Error) -> Bool = { _ in true }
    ) async {
        do {
            _ = try await body()
            recordFailure(name: name, detail: "期望抛出错误，但正常返回")
        } catch {
            if matching(error) {
                passed += 1
            } else {
                recordFailure(name: name, detail: "错误类型不符：\(error)")
            }
        }
    }

    private func recordFailure(name: String, detail: String) {
        failures.append(Failure(group: currentGroup, name: name, detail: detail))
        let line = "\(red)✗\(reset) [\(currentGroup)] \(name) — \(detail)"
        print(line)
    }

    /// Prints a summary and returns a process exit code.
    public func report() -> Int32 {
        print("")
        if failures.isEmpty {
            print("\(green)✓ 全部通过\(reset)：\(passed) 项检查")
            return 0
        }
        print("\(yellow)检查结果\(reset)：\(passed) 项通过，\(failures.count) 项失败")
        let grouped = Dictionary(grouping: failures, by: \.group)
        for (group, items) in grouped.sorted(by: { $0.key < $1.key }) {
            print("  \(group)：\(items.count) 项失败")
        }
        return 1
    }

    public func printBanner(_ text: String) {
        print("\n\u{001B}[1m\(text)\u{001B}[0m")
    }
}
