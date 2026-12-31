import Foundation
import GitKit

enum MergeReviewBench {
    static func run(repositoryPath: String, source: String, target: String) async throws {
        let url = URL(fileURLWithPath: repositoryPath).standardizedFileURL
        let repo = try await GitRepository.open(at: url)

        let diffStart = Date()
        let diff = try await repo.mergeReviewDiff(source: source, target: target)
        let diffMs = Date().timeIntervalSince(diffStart) * 1000
        print(String(format: "{\"scenario\":\"merge_review_diff\",\"files\":%d,\"ms\":%.1f}", diff.files.count, diffMs))

        let organizeStart = Date()
        _ = MergeReviewOrganizer.organize(diff.files)
        _ = MergeReviewOrganizer.sortByNameAndType(diff.files)
        let organizeMs = Date().timeIntervalSince(organizeStart) * 1000
        print(String(format: "{\"scenario\":\"merge_review_organize\",\"ms\":%.1f}", organizeMs))

        let analysisStart = Date()
        let analysis = try await repo.mergeReferenceAnalysis(for: diff)
        let analysisMs = Date().timeIntervalSince(analysisStart) * 1000
        print(String(format: "{\"scenario\":\"merge_review_analysis\",\"ms\":%.1f,\"treeNodes\":%d,\"edges\":%d,\"truncated\":%@}",
                     analysisMs,
                     analysis.tree.nodes.count,
                     analysis.fileTopology.edges.count,
                     analysis.isTruncated ? "true" : "false"))

        let moduleStart = Date()
        let workspace = MergeReviewModuleBuilder.build(files: diff.files, analysis: analysis)
        let moduleMs = Date().timeIntervalSince(moduleStart) * 1000
        print(String(format: "{\"scenario\":\"merge_review_modules\",\"modules\":%d,\"ms\":%.1f}",
                     workspace.modules.count, moduleMs))
    }
}
