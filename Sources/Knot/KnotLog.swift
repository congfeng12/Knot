import Foundation
import os

/// Central `os.Logger` categories. Console.app can filter by subsystem, and
/// release builds never write repository contents to stdout.
enum KnotLog {
    private static let subsystem = "com.knot.gitclient"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let git = Logger(subsystem: subsystem, category: "git")
    static let ui = Logger(subsystem: subsystem, category: "ui")
}
