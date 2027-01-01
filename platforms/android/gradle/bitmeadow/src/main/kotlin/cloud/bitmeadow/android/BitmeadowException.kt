package cloud.bitmeadow.android

class BitmeadowException internal constructor(
    operation: String,
    private val nativeCode: Int,
) : IllegalStateException("$operation failed: ${Bitmeadow.describeError(nativeCode)}") {
    fun code(): Int = nativeCode
}
