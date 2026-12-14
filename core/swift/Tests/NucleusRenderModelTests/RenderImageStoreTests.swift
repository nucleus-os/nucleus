import Testing

@testable import NucleusRenderModel

@Suite struct RenderImageStoreTests {
    private func source(_ name: String) -> ImageSource {
        ImageSource(
            path: name,
            maxWidth: 32,
            maxHeight: 32)
    }

    @Test func ordinarySourceChangeAllocatesANewHandle() {
        let store = ImageStore()
        let first = store.register(source("first"))
        let second = store.register(source("second"))

        #expect(first != second)
        #expect(store.source(first) == source("first"))
        #expect(store.source(second) == source("second"))
    }

    // MARK: - Identity

    /// A file is named by its path and bounds: registering that name again is
    /// the same registration, held once more.
    @Test func theSameFileAtTheSameBoundsIsOneRegistration() {
        let store = ImageStore()
        let first = store.register(source("image"))
        #expect(store.register(source("image")) == first)
        #expect(store.count == 1)

        store.release(first)
        #expect(store.source(first) == source("image"), "the second holder keeps it")
        store.release(first)
        #expect(store.count == 0)
    }

    /// Bounds are part of what gets decoded, so they are part of the name.
    @Test func theSameFileAtDifferentBoundsIsNot() {
        let store = ImageStore()
        let small = store.register(ImageSource(path: "/a.png", maxWidth: 22, maxHeight: 22))
        let large = store.register(ImageSource(path: "/a.png", maxWidth: 48, maxHeight: 48))
        #expect(small != large)
        #expect(store.count == 2)
    }

    /// Bytes are not a name. Each registration of in-memory content is its
    /// own, however alike the bytes, and ends without disturbing the other.
    @Test func inMemoryContentIsNeverSharedByItsBytes() {
        let store = ImageStore()
        let encoded = ImageSource(content: .encoded(bytes: [1, 2, 3]))
        let raw = ImageSource(
            content: .raw(
                RawPixelBuffer(width: 1, height: 1, order: .rgba, pixels: [1, 2, 3, 4])))
        for content in [encoded, raw] {
            let first = store.register(content)
            let second = store.register(content)
            #expect(first != second)
            store.release(first)
            #expect(store.source(first) == nil)
            #expect(store.source(second) == content)
            store.release(second)
        }
        #expect(store.count == 0)
    }

    /// A name that is free again names a new registration.
    @Test func aReleasedNameIsRegisteredAfresh() {
        let store = ImageStore()
        let first = store.register(source("image"))
        store.release(first)
        let second = store.register(source("image"))
        #expect(second != first)
        #expect(store.source(second) == source("image"))
    }

    /// In-memory content owns no name, so it can replace any handle's source,
    /// and a handle that held a name gives it up.
    @Test func replacementWithInMemoryContentReleasesTheName() {
        let store = ImageStore()
        let handle = store.register(source("image"))
        let bytes = ImageSource(content: .encoded(bytes: [1, 2, 3]))
        #expect(store.replace(handle, with: bytes))
        #expect(store.source(handle) == bytes)

        let named = store.register(source("image"))
        #expect(named != handle)
        #expect(store.replace(named, with: bytes), "another handle already holds these bytes")
    }

    @Test func retryQueuesAnExplicitGenerationMutation() {
        let store = ImageStore()
        let handle = store.register(source("image"))

        #expect(store.retry(handle))
        #expect(
            store.takeMutations()
                == [.retry(handle: handle)])
        #expect(store.takeMutations().isEmpty)
    }

    @Test func replacementPreservesHandleAndPublishesNewSource() {
        let store = ImageStore()
        let handle = store.register(source("old"))
        let replacement = source("new")

        #expect(store.replace(handle, with: replacement))
        #expect(store.source(handle) == replacement)
        #expect(
            store.takeMutations()
                == [
                    .replace(
                        handle: handle,
                        source: replacement)
                ])
    }

    @Test func replacementCannotStealAnotherLiveIdentity() {
        let store = ImageStore()
        let first = store.register(source("first"))
        let second = store.register(source("second"))

        #expect(!store.replace(first, with: source("second")))
        #expect(store.source(first) == source("first"))
        #expect(store.source(second) == source("second"))
        #expect(store.takeMutations().isEmpty)
    }

    @Test func finalReleaseQueuesEvictionExactlyOnce() {
        let store = ImageStore()
        let handle = store.register(source("image"))

        store.release(handle)
        store.release(handle)
        #expect(
            store.takeMutations()
                == [.evict(handle: handle)])
        #expect(store.takeMutations().isEmpty)
    }
}
