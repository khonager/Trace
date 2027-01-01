package chat.trace.client

import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// One-shot, process-local buffer. Never write OAuth codes to disk, logcat,
// preferences or analytics. Rust still checks exact redirect URI/state/PKCE.
object TraceAuthReturn {
    private const val PREFIX = "com.github.khonager.trace:/login?"
    private var pending: String? = null

    @Synchronized
    fun capture(intent: Intent?) {
        if (intent == null) return
        val raw = intent.dataString ?: return
        if (intent.action != Intent.ACTION_VIEW || !raw.startsWith(PREFIX) ||
            raw.length > 8192) return
        pending = raw
        // Prevent a subsequent onResume from replaying the same URI.
        intent.data = null
    }

    @Synchronized
    private fun take(): String? {
        val response = pending
        pending = null
        return response
    }

    fun install(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "chat.trace/rust-auth-return")
            .setMethodCallHandler { call, result ->
                if (call.method == "take") result.success(take())
                else result.notImplemented()
            }
    }
}
