package dev.nucleus.probe

import android.app.Activity
import android.content.pm.ActivityInfo
import android.os.Bundle
import android.util.Log
import android.view.KeyEvent
import android.view.View
import android.widget.LinearLayout
import dev.nucleus.android.NucleusView

/** Two live applications using only the release AAR. */
class ProbeActivity : Activity() {
    private lateinit var row: LinearLayout
    private lateinit var left: NucleusView
    private lateinit var right: NucleusView

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.setDecorFitsSystemWindows(false)
        row = LinearLayout(this)
        left = attach()
        right = attach()
        setContentView(row)
    }

    private fun attach() = NucleusView(this).also {
        row.addView(it, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f))
    }

    override fun onStart() {
        super.onStart()
        left.start()
        right.start()
    }

    override fun onStop() {
        left.stop()
        right.stop()
        super.onStop()
    }

    override fun onDestroy() {
        left.close()
        right.close()
        super.onDestroy()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action != KeyEvent.ACTION_DOWN) return super.dispatchKeyEvent(event)
        when (event.keyCode) {
            KeyEvent.KEYCODE_F1 -> requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
            KeyEvent.KEYCODE_F2 -> left.visibility = View.INVISIBLE
            KeyEvent.KEYCODE_F3 -> left.visibility = View.VISIBLE
            KeyEvent.KEYCODE_F4 -> {
                val previous = right
                previous.close { Log.i("Probe", "right retired") }
                row.removeView(previous)
                right = attach()
                right.start()
            }
            KeyEvent.KEYCODE_F5 -> {
                Log.i("Probe", "surfaces ${left.host().postedSurface()} ${right.host().postedSurface()}")
            }
            else -> return super.dispatchKeyEvent(event)
        }
        return true
    }
}
