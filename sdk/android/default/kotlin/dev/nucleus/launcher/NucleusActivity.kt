package dev.nucleus.launcher

import android.app.Activity
import android.os.Bundle
import dev.nucleus.android.NucleusView

/** Hosts the selected Swift application across surface changes. */
class NucleusActivity : Activity() {
    private lateinit var content: NucleusView

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.setDecorFitsSystemWindows(false)
        content = NucleusView(this)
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
