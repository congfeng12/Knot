import Foundation
import GitKit
import PlatformKit

extension ReleaseProjectProfileStore {
    @MainActor
    static func identity(for model: RepoViewModel) -> ReleaseProjectIdentity {
        ReleaseProjectIdentity.resolve(
            remotes: model.snapshot.remotes,
            repositoryURL: model.repositoryURL,
            preferredName: model.repositoryName
        )
    }
}
