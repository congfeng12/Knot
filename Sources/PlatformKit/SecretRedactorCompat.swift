import GitKit

/// Compatibility alias: the redactor lives in GitKit so `GitError` can use it
/// without creating a GitKit → PlatformKit dependency cycle.
public typealias SecretRedactor = GitKit.SecretRedactor
