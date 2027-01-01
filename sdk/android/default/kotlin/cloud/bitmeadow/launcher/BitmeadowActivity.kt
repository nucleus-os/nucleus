package cloud.bitmeadow.launcher

import android.app.Activity
import android.os.Bundle
import cloud.bitmeadow.android.BitmeadowView

/** Hosts the selected Swift application across surface changes. */
class BitmeadowActivity : Activity() {
    private lateinit var content: BitmeadowView

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.setDecorFitsSystemWindows(false)
        content = BitmeadowView(this)
        setContentView(content)
    }

    override fun onStart() {
        super.onStart()
        content.start()
    }

    override fun onStop() {
        content.stop()
        super.onStop()
    }

    override fun onDestroy() {
        content.close()
        super.onDestroy()
    }
}
