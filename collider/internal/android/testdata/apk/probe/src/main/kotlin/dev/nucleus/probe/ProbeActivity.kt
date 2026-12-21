package dev.nucleus.probe

import android.app.Activity
import android.content.pm.ActivityInfo
import android.os.Bundle
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.util.Log
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.widget.LinearLayout
import dev.nucleus.android.NucleusView

/** Two live applications using only the release AAR. */
class ProbeActivity : Activity() {
    private var editOnTap = false
    private lateinit var row: LinearLayout
    private lateinit var left: NucleusView
    private lateinit var right: NucleusView

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        // The fixture owns this directory. Swift reads the bundled value and
        // saves edits separately so a cold launch never overwrites a note.
        assets.open("trail.txt").use { input ->
            filesDir.resolve("trail.txt").outputStream().use { input.copyTo(it) }
        }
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

    // Arm before the tap. Once the field has focus the IME may consume
    // hardware keys before dispatchKeyEvent reaches the activity.
    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val handled = super.dispatchTouchEvent(event)
        if (editOnTap && event.actionMasked == MotionEvent.ACTION_UP) {
            editOnTap = false
            left.post {
                check(left.onCheckIsTextEditor()) { "Expected focused Swift editor" }
                val connection = checkNotNull(left.onCreateInputConnection(EditorInfo()))
                check(connection.setComposingText("Pi", 1))
                check(connection.commitText("Pier", 1))
                check(connection.finishComposingText())
                connection.closeConnection()
                getSystemService(InputMethodManager::class.java)
                    .hideSoftInputFromWindow(left.windowToken, 0)
                Log.i("Probe", "committed")
            }
        }
        return handled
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
            KeyEvent.KEYCODE_F6 -> editOnTap = true
            KeyEvent.KEYCODE_F5 -> {
                Log.i("Probe", "surfaces ${left.host().postedSurface()} ${right.host().postedSurface()}")
            }
            else -> return super.dispatchKeyEvent(event)
        }
        return true
    }
}
