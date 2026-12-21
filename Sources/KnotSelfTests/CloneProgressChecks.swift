import Foundation
import GitKit

/// Self checks for parsing `git clone --progress` output into monotonic stages.
public enum CloneProgressChecks {
    public static func run(_ c: Checker) async {
        await c.run("GitCloneProgress") {
            var progress = GitCloneProgress()
            c.equal("initial stage is preparing", progress.stage, .preparing)
            c.equal("initial fraction is zero", progress.fraction, 0)
            c.check("initial progress is unmeasured", !progress.hasMeasuredProgress)
            c.equal("initial detail is nil", progress.detail, nil)

            _ = progress.consume("Cloning into 'repo'...")
            c.equal("cloning line keeps preparing stage", progress.stage, .preparing)
            c.equal("cloning detail recorded", progress.detail, "Cloning into 'repo'...")

            _ = progress.consume("remote: Enumerating objects: 120, done.")
            c.equal("enumerating stage detected", progress.stage, .enumerating)
            c.check("enumerating without percent stays unmeasured", !progress.hasMeasuredProgress)

            _ = progress.consume("remote: Counting objects: 100% (120/120), done.")
            c.equal("counting stage detected", progress.stage, .counting)
            c.check("counting percentage marks measured", progress.hasMeasuredProgress)
            c.check("counting maps to its slice", abs(progress.fraction - 0.05) < 0.0001)

            _ = progress.consume("remote: Compressing objects: 100% (60/60), done.")
            c.equal("compressing stage detected", progress.stage, .compressing)
            c.check("compressing maps to its slice", abs(progress.fraction - 0.08) < 0.0001)

            _ = progress.consume("Receiving objects:  42% (51/120), 1.20 MiB | 3.4 MiB/s")
            c.equal("receiving stage detected", progress.stage, .receiving)
            c.equal("stage percentage recorded", progress.stageFraction, 0.42)
            c.check("receiving maps within overall progress", abs(progress.fraction - 0.3824) < 0.0001)

            _ = progress.consume("Receiving objects: 100% (120/120), done.")
            c.check("receiving completion reaches slice end", abs(progress.fraction - 0.80) < 0.0001)

            _ = progress.consume("Resolving deltas:  50% (10/20), done.")
            c.equal("resolving stage detected", progress.stage, .resolving)
            c.check("resolving maps within overall progress", abs(progress.fraction - 0.87) < 0.0001)

            _ = progress.consume("Resolving deltas: 100% (20/20), done.")
            c.check("resolving completion reaches slice end", abs(progress.fraction - 0.94) < 0.0001)

            _ = progress.consume("Updating files:  50% (5/10)")
            c.equal("updating stage detected", progress.stage, .updating)
            c.check("updating maps within overall progress", abs(progress.fraction - 0.97) < 0.0001)

            _ = progress.consume("Updating files: 100% (10/10), done.")
            c.check("updating completion reaches full progress", abs(progress.fraction - 1.0) < 0.0001)

            let completedDetail = progress.detail
            _ = progress.consume("remote: Compressing objects: 100% (60/60), done.")
            c.equal("late earlier-stage line does not move stage back", progress.stage, .updating)
            c.check("late earlier-stage line does not reduce fraction", abs(progress.fraction - 1.0) < 0.0001)
            c.equal("late earlier-stage line still updates detail", progress.detail, "remote: Compressing objects: 100% (60/60), done.")
            c.notEqual("detail changed after late line", progress.detail, completedDetail)

            _ = progress.consume("   ")
            c.equal("blank line ignored", progress.detail, "remote: Compressing objects: 100% (60/60), done.")

            var completed = progress
            completed.complete()
            c.equal("complete sets completed stage", completed.stage, .completed)
            c.equal("complete sets fraction one", completed.fraction, 1)
            c.check("complete marks measured", completed.hasMeasuredProgress)

            var ansiProgress = GitCloneProgress()
            _ = ansiProgress.consume("\u{001B}[0KReceiving objects:  25% (25/100), 512 KiB")
            c.equal("ANSI-cleaned receiving line detected", ansiProgress.stage, .receiving)
            c.check("ANSI sequences stripped from detail", ansiProgress.detail?.contains("\u{001B}") == false)
            c.check("ANSI line maps to receiving slice", abs(ansiProgress.fraction - 0.26) < 0.0001)

            var localClone = GitCloneProgress()
            _ = localClone.consume("Cloning into 'local'...")
            _ = localClone.consume("done.")
            c.equal("local clone without percentages keeps stage", localClone.stage, .preparing)
            c.check("local clone stays unmeasured before completion", !localClone.hasMeasuredProgress)
            localClone.complete()
            c.equal("local clone completion reaches full progress", localClone.fraction, 1)
        }

        await c.run("GitExecutor stderr streaming") {
            final class Box: @unchecked Sendable {
                private let lock = NSLock()
                private var storage: [String] = []

                func append(_ line: String) {
                    lock.lock()
                    storage.append(line)
                    lock.unlock()
                }

                func snapshot() -> [String] {
                    lock.lock()
                    defer { lock.unlock() }
                    return storage
                }
            }

            let box = Box()
            let executor = GitExecutor(executableURL: URL(fileURLWithPath: "/bin/sh"))
            let options = GitRunOptions(timeout: 5, onStandardErrorLine: { line in
                box.append(line)
            })
            let task = Task {
                try await executor.run(
                    ["-c", "printf 'progress 10\\n' >&2; sleep 1; printf 'progress 100\\n' >&2"],
                    in: URL(fileURLWithPath: NSTemporaryDirectory()),
                    options: options
                )
            }
            try await Task.sleep(nanoseconds: 400_000_000)
            let midLines = box.snapshot()
            c.check("first stderr line streams before exit", midLines.contains("progress 10"))
            c.check("later stderr line has not arrived yet", !midLines.contains("progress 100"))

            let result = try await task.value
            let finalLines = box.snapshot()
            c.check("second stderr line streams after delay", finalLines.contains("progress 100"))
            c.check("collected stderr still contains both lines", result.stderrString.contains("progress 100"))
        }
    }
}
