func assetProviderErrorCode(_ error: Error) -> Int32 {
    switch error {
    case AssetReadError.pathRejected: return JNIError.assetPathRejected
    case AssetReadError.openFailed: return JNIError.assetOpenFailed
    case AssetReadError.readFailed: return JNIError.assetReadFailed
    default: return JNIError.assetReadFailed
    }
}

// MARK: - Load / smoke

/// Return the qualification library marker.
@c
public func Java_dev_nucleus_android_NucleusNative_smokeValue(
    _ env: UnsafeMutableRawPointer?,
    _ clazz: UnsafeMutableRawPointer?
) -> Int32 {
    return 6404
}
