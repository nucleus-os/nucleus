package dev.nucleus.android.smoke

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import dev.nucleus.android.Nucleus
import dev.nucleus.android.NucleusHost
import dev.nucleus.android.NucleusView

class SmokeActivity : Activity() {
    private var view: NucleusView? = null
    private var replacements = 0
    private var sample = 0L
    private val consumer by lazy { intent.getStringExtra("application") ?: "CapeSolis" }
    private val launch by lazy { intent.getStringExtra("launch") ?: "manual" }
    private var resumed = false
    private val diagnosticsReporter = object : Runnable {
        override fun run() {
            reportDiagnostics("periodic")
            val currentView = view
            if (resumed && currentView != null && !currentView.isClosed()) {
                currentView.postDelayed(this, 1_000)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.setDecorFitsSystemWindows(false)
        Log.i(TAG, "onCreate savedState=${savedInstanceState != null}")
        runHeadlessSmoke()
        verifyRuntime()
        installView()
    }

    // Function keys exercise the live, focused activity without a new
    // intent pausing it and revoking the very surface under test.
    private fun handleStageKey(event: KeyEvent): Boolean {
        val stage = when (event.keyCode) {
            KeyEvent.KEYCODE_F1 -> "ime"
            KeyEvent.KEYCODE_F2 -> "queued"
            KeyEvent.KEYCODE_F3 -> "submitted"
            KeyEvent.KEYCODE_F4 -> "presented"
            KeyEvent.KEYCODE_F5 -> "close"
            KeyEvent.KEYCODE_F6 -> "ui"
            KeyEvent.KEYCODE_F7 -> "recording"
            KeyEvent.KEYCODE_F8 -> "retirement"
            KeyEvent.KEYCODE_F9 -> "release"
            else -> return false
        }
        if (event.action == KeyEvent.ACTION_UP) exercise(stage)
        return true
    }

    private fun exercise(stage: String) {
        val target = view ?: return
        when (stage) {
            "ui", "recording", "retirement", "release" -> {
                val hold = when (stage) {
                    "ui" -> NucleusHost.Stall.UI
                    "recording" -> NucleusHost.Stall.RECORDING
                    "retirement" -> NucleusHost.Stall.RETIREMENT
                    else -> NucleusHost.Stall.NONE
                }
                target.referenceStall(hold)
                reportDiagnostics("stall-$stage")
            }
            "ime" -> {
                check(target.onCheckIsTextEditor())
                val stale = checkNotNull(target.onCreateInputConnection(EditorInfo()))
                val connection = checkNotNull(target.onCreateInputConnection(EditorInfo()))
                check(!stale.commitText("stale", 1))
                check(connection.setComposingText("tr", 1))
                check(connection.setComposingText("trai", 1))
                check(connection.commitText("trail", 1))
                check(connection.finishComposingText())
                // The qualification connections displaced Android's own
                // connection. Rebind it before injecting the next key.
                connection.closeConnection()
                target.post {
                    if (target !== view) return@post
                    val input = checkNotNull(getSystemService(InputMethodManager::class.java))
                    input.restartInput(target)
                    input.hideSoftInputFromWindow(target.windowToken, 0)
                    reportDiagnostics("committed")
                }
                return
            }
            "queued", "submitted", "presented", "close" -> {
                val hold = when (stage) {
                    "queued" -> NucleusHost.ReferenceHold.QUEUED
                    "submitted" -> NucleusHost.ReferenceHold.SUBMITTED
                    else -> NucleusHost.ReferenceHold.PRESENTED
                }
                target.host().armSurfaceLoss(hold) {
                    check(target === view)
                    reportDiagnostics("held-$stage")
                    if (stage == "close") {
                        target.removeCallbacks(diagnosticsReporter)
                        target.close { Log.i(TAG, "retired replacements=$replacements") }
                        target.close()
                        target.visibility = View.GONE
                        view = null
                    } else {
                        target.visibility = View.INVISIBLE
                        target.post {
                            check(!target.isSurfaceAttached() && !target.isRuntimeStarted())
                            reportDiagnostics("revoked-$stage")
                            target.visibility = View.VISIBLE
                            check(target.requestFocus())
                        }
                    }
                }
                reportDiagnostics("armed-$stage")
                return
            }
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        Log.i(TAG, "trim level=$level resumed=$resumed replacements=$replacements")
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra("landscape", false)) {
            requestedOrientation = android.content.pm.ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
            return
        }
        if (!intent.getBooleanExtra("replace", false)) return
        view?.let {
            it.removeCallbacks(diagnosticsReporter)
            val prior = replacements
            it.close { Log.i(TAG, "retired replacements=$prior") }
        }
        replacements++
        installView(idle = intent.getBooleanExtra("idle", false))
        if (resumed) {
            view?.start()
            scheduleDiagnostics(250)
        }
    }

    private fun installView(idle: Boolean = false) {
        val smokeView = NucleusView(this)
        if (!idle) {
            val layer = java.io.File(applicationInfo.nativeLibraryDir, "libVkLayer_khronos_validation.so")
            smokeView.host().selectApplication(consumer, layer.isFile)
        }
        smokeView.setOnTouchListener { target, _ ->
            target.post { reportDiagnostics("touch") }
            false
        }
        smokeView.setOnKeyListener { target, _, event ->
            if (handleStageKey(event)) return@setOnKeyListener true
            target.post { reportDiagnostics("key") }
            false
        }
        view = smokeView
        setContentView(smokeView)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        Log.i(TAG, "onResume")
        view?.let {
            it.start()
            scheduleDiagnostics(250)
        }
    }

    override fun onPause() {
        Log.i(TAG, "onPause")
        resumed = false
        view?.let {
            it.removeCallbacks(diagnosticsReporter)
            reportDiagnostics("pause-before-stop")
            it.stop()
            reportDiagnostics("pause-after-stop")
        }
        super.onPause()
    }

    override fun onDestroy() {
        Log.i(TAG, "onDestroy finishing=$isFinishing")
        view?.let {
            it.removeCallbacks(diagnosticsReporter)
            reportDiagnostics("destroy-before-close")
            it.close()
            view = null
        }
        super.onDestroy()
    }

    private fun scheduleDiagnostics(delayMillis: Long) {
        val currentView = view
        if (currentView == null || currentView.isClosed()) {
            return
        }
        currentView.removeCallbacks(diagnosticsReporter)
        currentView.postDelayed(diagnosticsReporter, delayMillis)
    }

    // Multiple ELF segments of the same file are normal. A second provider is not.
    private fun verifyRuntime() {
        val manifest = assets.open("nucleus-runtime.json").bufferedReader().use {
            org.json.JSONObject(it.readText())
        }
        val loaded = java.io.File("/proc/self/maps").useLines { lines ->
            lines.mapNotNull { line ->
                val start = line.indexOf('/')
                if (start < 0) null else line.substring(start)
            }.filter { it.endsWith(".so") }.distinct().groupBy { it.substringAfterLast('/') }
        }
        val names = manifest.keys().asSequence().toSet()
        for (name in names) {
            val paths = loaded[name].orEmpty()
            // Android itself may use a system libc++. Inspect the app's NDK copy.
            val providers = if (name == "libc++_shared.so") {
                paths.filter { it.startsWith(applicationInfo.nativeLibraryDir + "/") }
            } else paths
            check(providers.size == 1) { "Expected one loaded provider for $name, found $paths" }
        }
        Log.i(TAG, "Verified loaded native libraries: ${names.sorted()}")
    }

    private fun runHeadlessSmoke() {
        NucleusHost(this).use { host ->
            fun reject(name: String) {
                val failure = runCatching { host.selectApplication(name, false) }.exceptionOrNull()
                check(failure is IllegalStateException && failure.message?.contains(name) == true)
            }
            reject("Unregistered")
            host.selectApplication("ColorSwitch", false)
            reject("CapeSolis")
            check(host.postedSurface() == null)
        }
        val combined = Nucleus.smokeValue()
        check(combined == 6404) { "Nucleus smoke value did not match" }

        NucleusHost(this).use { host ->
            val assetSmoke = host.assetSmokeValue("nucleus-smoke.txt")
            check(assetSmoke > 0) { "Nucleus asset smoke value did not match" }
            host.windowAttached()
            host.windowFocusChanged(true)
            host.configurationChanged(1, 1, resources.displayMetrics.density)
            host.imeStateChanged(false)

            val now = SystemClock.uptimeMillis()
            val touch = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, 2.0f, 3.0f, 0)
            try {
                host.touchEvent(touch)
            } finally {
                touch.recycle()
            }
            host.keyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_A, 0))

            val inputDiagnostics = host.diagnostics()
            check(inputDiagnostics.touchEventCount == 1L && inputDiagnostics.keyEventCount == 1L) {
                "Nucleus input diagnostics did not match"
            }
            check(inputDiagnostics.configurationGeneration != 0L && inputDiagnostics.imeChangeCount != 0L) {
                "Nucleus lifecycle diagnostics did not match"
            }

            val eventSmoke = host.eventQueueSmokeValue()
            check(eventSmoke > 0) { "Nucleus event smoke value did not match" }
            host.runtimeAttach()
            host.runtimeStart()
            host.runtimeFrame(1_000_000L, 0L, 0L)
            host.runtimeStop()
            val renderSmoke = host.renderSmokeValue()
            check(renderSmoke > 0) { "Nucleus render smoke value did not match" }
            val renderStatus = host.renderStatusCode()
            check(renderStatus == Nucleus.RENDER_STATUS_NO_SURFACE || renderStatus == Nucleus.RENDER_STATUS_POSTED) {
                "Nucleus render status did not match"
            }
            val runtimeSmoke = host.runtimeSmokeValue()
            check(runtimeSmoke > 0) { "Nucleus runtime smoke value did not match" }
            val runtimeVerification = host.runtimeVerificationValue()
            check(runtimeVerification > 0) { "Nucleus runtime verification value did not match" }
            host.runtimeDetach()
            host.start()
            host.stop()

            val diagnostics = host.diagnostics()
            check(
                diagnostics.hostStartCount != 0L &&
                    diagnostics.hostStopCount != 0L &&
                    diagnostics.runtimeAttachCount != 0L &&
                    diagnostics.runtimeDetachCount != 0L,
            ) {
                "Nucleus runtime diagnostics did not match"
            }
            Log.i(TAG, "headless diagnostics $diagnostics")
        }
    }

    private fun reportDiagnostics(marker: String) {
        val currentView = view
        if (currentView == null || currentView.isClosed()) {
            return
        }

        if (marker == "periodic" && resumed && currentView.hasWindowFocus()) {
            val surface = currentView.host().postedSurface() ?: "none"
            Log.i(TAG, "frame app=$consumer launch=$launch pid=${android.os.Process.myPid()} view=$replacements surface=$surface sample=${++sample}")
        }
        val diagnostics = currentView.diagnostics()
        val statusName = renderStatusName(diagnostics.renderStatusCode)
        val keyboard = currentView.rootWindowInsets?.getInsets(WindowInsets.Type.ime())?.bottom ?: 0
        Log.i(TAG, "$marker replacements=$replacements renderStatus=$statusName keyboard=$keyboard $diagnostics")
    }

    companion object {
        private const val TAG = "NucleusSmoke"

        private fun renderStatusName(status: Int): String = when (status) {
            Nucleus.RENDER_STATUS_NONE -> "none"
            Nucleus.RENDER_STATUS_POSTED -> "posted"
            Nucleus.RENDER_STATUS_NO_SURFACE -> "no-surface"
            Nucleus.RENDER_STATUS_INVALID_SURFACE -> "invalid-surface"
            Nucleus.RENDER_STATUS_RECREATED -> "recreated"
            Nucleus.RENDER_STATUS_ACQUIRE_FAILED -> "acquire-failed"
            Nucleus.RENDER_STATUS_RENDER_FAILED -> "render-failed"
            Nucleus.RENDER_STATUS_PRESENT_FAILED -> "present-failed"
            else -> "unknown-$status"
        }
    }
}
