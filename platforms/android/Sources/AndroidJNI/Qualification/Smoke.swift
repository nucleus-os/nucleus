func assetProviderErrorCode(_ error: Error) -> Int32 {
    switch error {
    case AssetReadError.pathRejected: return JNIError.assetPathRejected
    case AssetReadError.openFailed: return JNIError.assetOpenFailed
    case AssetReadError.readFailed: return JNIError.assetReadFailed
    default: return JNIError.assetReadFailed
    }
}
