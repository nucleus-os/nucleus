package cloud.bitmeadow.android

import android.content.Context

/** View with the qualification host and frame barriers. */
class QualificationView(context: Context) : BitmeadowView(context, null, 0, QualificationHost(context)) {
    override fun host(): QualificationHost = super.host() as QualificationHost

    fun diagnostics() = host().diagnostics()

    fun referenceStall(stage: QualificationHost.Stall) {
        host().referenceStall(stage)
        if (stage == QualificationHost.Stall.NONE) frameLoop.suspendDelivery(false)
    }

    internal override fun afterFrame() {
        if (host().withholdingUI()) frameLoop.suspendDelivery(true)
    }
}
