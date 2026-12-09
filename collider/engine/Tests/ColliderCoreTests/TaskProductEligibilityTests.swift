import ColliderCore
import SystemPackage
import Testing

/// A task whose outputs only mark local state -- dependency checkouts in a
/// scratch -- must never come from the store: the fetched marker would claim
/// checkouts the machine does not have.
@Test func unstorableTasksAreNeverProducts() {
    let cache = FilePath("/nucleus/cache")
    let placement = IdentityPathMap(roots: [IdentityPathRoot(name: "cache", path: cache)])
    func task(isStorable: Bool) -> TaskDeclaration {
        TaskDeclaration(
            id: TaskID(rawValue: "fixture.resolve"),
            component: ComponentID(rawValue: "fixture"),
            postconditions: [
                PathPostcondition(
                    path: cache.appending("scratch/.collider/dependencies-resolved"),
                    validation: .regularFile)
            ],
            isStorable: isStorable)
    }
    #expect(task(isStorable: true).isProductEligible(placement: placement))
    #expect(!task(isStorable: false).isProductEligible(placement: placement))
}
