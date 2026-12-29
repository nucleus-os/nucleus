package import RenderModel

/// A snapshot of immutable painting descriptions. The scene compiler edits
/// a page when the first layer starts or the last layer stops using a
/// painting. A frame can keep reading the old page until its lease ends.
package struct FramePaints: Sendable, ExpressibleByDictionaryLiteral {
    private var contents = LayerIndex<PaintContentStore.Content>()
    /// Only these require image, effect or color decisions at frame time.
    package private(set) var dynamic: [PaintContentHandle: PaintContentStore.Content] = [:]
    var count: Int { contents.count }

    package init(dictionaryLiteral entries: (PaintContentHandle, PaintContentStore.Content)...) {
        for (handle, content) in entries { self[handle] = content }
    }

    package subscript(handle: PaintContentHandle) -> PaintContentStore.Content? {
        get { contents[handle.raw] }
        set {
            contents[handle.raw] = newValue
            if let content = newValue,
                content.needsExtendedRange || !content.imageDependencies.isEmpty
                    || content.commands.contains(where: { $0.effectHandle != 0 })
            {
                dynamic[handle] = content
            } else if dynamic[handle] != nil {
                dynamic[handle] = nil
            }
        }
    }
}
