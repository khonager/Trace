package chat.trace.client

import android.app.Application
import android.content.Context

class TraceRustProbe : Application() {
    companion object {
        @JvmStatic private external fun initialize(context: Context)
    }
    override fun onCreate() {
        super.onCreate()
        System.loadLibrary("trace_sandbox")
        initialize(applicationContext)
    }
}
