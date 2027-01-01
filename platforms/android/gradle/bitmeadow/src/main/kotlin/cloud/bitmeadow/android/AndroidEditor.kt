package cloud.bitmeadow.android

import android.text.InputType
import android.view.KeyEvent
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager

/** One UI-looper connection per focused Swift client. Revoke it before detaching. */
internal class AndroidEditor(private val view: BitmeadowView, private val requestFrame: () -> Unit) {
    private val host = view.host()
    private var editor = 0L
    private var connection: Connection? = null
    val active get() = editor != 0L

    fun refresh() {
        val next = if (view.isRuntimeStarted() && view.isAttachedToWindow && view.isFocused) host.editorID() else 0L
        if (next != editor) change(next)
    }

    fun detach() {
        if (active) change(0L)
    }

    private fun change(next: Long) {
        connection?.closeConnection()
        editor = next
        host.imeStateChanged(active)
        val input = view.context.getSystemService(InputMethodManager::class.java) ?: return
        input.restartInput(view)
        if (active) input.showSoftInput(view, 0)
        else input.hideSoftInputFromWindow(view.windowToken, 0)
    }

    fun connect(attrs: EditorInfo): InputConnection? {
        if (!active) return null
        connection?.closeConnection()
        attrs.inputType = InputType.TYPE_CLASS_TEXT
        attrs.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI
        return Connection(editor).also { connection = it }
    }

    private inner class Connection(val id: Long) : BaseInputConnection(view, true) {
        private var marked: String? = null

        private fun current() = connection === this && editor == id && host.editorID() == id

        private fun update(value: String, composing: Boolean): Boolean {
            if (!current() || !host.editText(id, value, composing)) return false
            marked = if (composing) value else null
            requestFrame()
            return true
        }

        override fun setComposingText(text: CharSequence, newCursorPosition: Int) =
            update(text.toString(), true)

        override fun commitText(text: CharSequence, newCursorPosition: Int) =
            update(text.toString(), false)

        override fun finishComposingText(): Boolean = marked?.let { update(it, false) } ?: current()

        override fun sendKeyEvent(event: KeyEvent): Boolean {
            if (!current()) return false
            // Re-enter the focused view's normal dispatch path, including
            // listeners. Forwarding straight to JNI would bypass them.
            return view.dispatchKeyEvent(event)
        }

        override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
            if (beforeLength != 1 || afterLength != 0 || !current()) return false
            return sendKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DEL)) &&
                sendKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DEL))
        }

        override fun closeConnection() {
            if (connection !== this) return
            finishComposingText()
            connection = null
            super.closeConnection()
        }
    }
}
