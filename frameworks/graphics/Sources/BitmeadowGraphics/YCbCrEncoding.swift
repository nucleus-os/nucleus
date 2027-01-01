/// How a buffer's Y'CbCr samples encode R'G'B', which the surface's color
/// space then reads.
package struct YCbCrEncoding: Sendable, Hashable {
    /// The matrix's coefficients, non-constant luminance.
    package enum Matrix: Sendable, Hashable, CaseIterable { case bt601, bt709, bt2020 }

    package enum Range: Sendable, Hashable, CaseIterable {
        case full
        /// Y' from 16 to 235 and chroma from 16 to 240, in 8 bits.
        case limited
    }

    /// Where a chroma sample lies among the pixels it covers along an axis.
    package enum ChromaPosition: Sendable, Hashable, CaseIterable {
        /// On the first of them.
        case cosited
        /// Halfway between them.
        case midpoint
    }

    package var matrix: Matrix
    package var range: Range
    package var chromaX: ChromaPosition
    package var chromaY: ChromaPosition

    package init(
        matrix: Matrix = .bt709, range: Range = .limited, chromaX: ChromaPosition = .cosited,
        chromaY: ChromaPosition = .midpoint
    ) {
        self.matrix = matrix
        self.range = range
        self.chromaX = chromaX
        self.chromaY = chromaY
    }

    /// What video whose source declares nothing holds: high-definition
    /// broadcast's encoding.
    package static let undeclared = YCbCrEncoding()
}
