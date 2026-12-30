package chat.trace.client

import android.app.*
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest
import java.util.UUID
import org.json.JSONObject
import org.unifiedpush.android.connector.*
import org.unifiedpush.android.connector.data.PushEndpoint
import org.unifiedpush.android.connector.data.PushMessage

/** The distributor's authenticated connector invokes this even without a Flutter engine. */
class TracePush : PushService() {
    companion object {
        private const val CHANNEL = "trace_activity"
        private const val ID = 417
        private const val TAP = "trace_alert_handle"
        private fun prefs(c: Context) = c.getSharedPreferences("trace-delivery", Context.MODE_PRIVATE)
        private fun manager(c: Context) = c.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        private fun hash(text: String) = MessageDigest.getInstance("SHA-256")
            .digest(text.toByteArray()).joinToString("") { "%02x".format(it) }
        private var pending: Pair<String, MethodChannel.Result>? = null
        private var tapped: String? = null
        @Volatile var visible = false

        fun permitted(c: Context): Boolean {
            val manager = manager(c)
            if (Build.VERSION.SDK_INT >= 33 && c.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) return false
            if (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled()) return false
            if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(NotificationChannel(CHANNEL, "New activity", NotificationManager.IMPORTANCE_DEFAULT))
                if (manager.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE) return false
            }
            return true
        }

        fun acceptTap(c: Context, intent: Intent?) {
            val nonce = intent?.getStringExtra(TAP) ?: return
            intent.removeExtra(TAP)
            val p = prefs(c)
            if (nonce == p.getString("nonce", null)) {
                tapped = p.getString("room", null)
                p.edit().remove("nonce").apply()
            }
        }

        private fun clear(c: Context) {
            tapped = null
            prefs(c).edit().clear().commit()
            manager(c).cancel(ID)
        }

        fun handle(c: Context, call: MethodCall, result: MethodChannel.Result) {
            val p = prefs(c)
            val instance = call.argument<String>("instance") ?: ""
            when (call.method) {
                "providers" -> result.success(UnifiedPush.getDistributors(c))
                "permission", "permitted" -> result.success(permitted(c))
                "register" -> {
                    val provider = call.argument<String>("provider") ?: ""
                    require(instance.isNotEmpty() && pending == null && provider in UnifiedPush.getDistributors(c))
                    UnifiedPush.saveDistributor(c, provider)
                    pending = instance to result
                    Handler(Looper.getMainLooper()).postDelayed({
                        if (pending?.second === result) {
                            pending = null
                            result.success(null)
                        }
                    }, 20000)
                    try {
                        UnifiedPush.register(c, instance)
                    } catch (_: Exception) {
                        pending = null
                        result.success(null)
                    }
                }
                "disable" -> {
                    if (instance == p.getString("id", null)) clear(c)
                    if (instance.isNotEmpty()) UnifiedPush.unregister(c, instance)
                    result.success(null)
                }
                "active" -> result.success(instance == p.getString("id", null))
                "activate" -> {
                    require(instance.isNotEmpty())
                    clear(c)
                    p.edit().putString("id", instance).putString("key", hash(call.argument<String>("endpoint")!!)).commit()
                    result.success(null)
                }
                "rooms" -> {
                    if (instance != p.getString("id", null)) { result.success(null); return }
                    val rooms = call.argument<List<String>>("rooms").orEmpty().associateBy { hash(instance + it) }
                    p.edit().putStringSet("rooms", rooms.keys.toSet()).apply()
                    val room = rooms[tapped]
                    tapped = null
                    if (visible || !rooms.containsKey(p.getString("room", null))) manager(c).cancel(ID)
                    result.success(room)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewEndpoint(endpoint: PushEndpoint, instance: String) {
        if (pending?.first == instance) {
            val reply = pending?.second
            pending = null
            reply?.success(if (endpoint.temporary) null else endpoint.url)
        } else if (!endpoint.temporary && prefs(this).getString("id", null) == instance &&
                   hash(endpoint.url) != prefs(this).getString("key", null)) {
            clear(this)
        }
    }

    override fun onRegistrationFailed(reason: FailedReason, instance: String) {
        if (pending?.first == instance) {
            val reply = pending?.second
            pending = null
            reply?.success(null)
        }
    }

    override fun onUnregistered(instance: String) {
        if (prefs(this).getString("id", null) == instance) clear(this)
        onRegistrationFailedForPending(instance)
    }

    private fun onRegistrationFailedForPending(instance: String) {
        if (pending?.first != instance) return
        val reply = pending?.second
        pending = null
        reply?.success(null)
    }

    override fun onMessage(message: PushMessage, instance: String) {
        try {
            val p = prefs(this)
            if (instance != p.getString("id", null) || message.content.size > 65536) return
            val data = JSONObject(String(message.content, Charsets.UTF_8)).getJSONObject("notification")
            val room = data.optString("room_id")
            val event = data.optString("event_id")
            if (!room.startsWith("!") || !event.startsWith("$") || data.has("content") || data.has("sender")) return
            val roomHash = hash(instance + room)
            if (p.getStringSet("rooms", emptySet())?.contains(roomHash) != true) return
            val seen = p.getString("seen", "").orEmpty().split(",").takeLast(127)
            val key = hash(roomHash + event)
            if (key in seen) return
            p.edit().putString("seen", (seen + key).joinToString(",")).apply()
            if (visible || !permitted(this)) return
            val nonce = UUID.randomUUID().toString()
            p.edit().putString("nonce", nonce).putString("room", roomHash).apply()
            val tap = PendingIntent.getActivity(this, ID,
                Intent(this, MainActivity::class.java).putExtra(TAP, nonce)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            @Suppress("DEPRECATION")
            val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else Notification.Builder(this)
            manager(this).notify(ID, builder.setSmallIcon(android.R.drawable.stat_notify_chat)
                .setContentTitle("Trace").setContentText("New activity")
                .setVisibility(Notification.VISIBILITY_PRIVATE).setContentIntent(tap)
                .setAutoCancel(true).build())
        } catch (_: Exception) {
            // Drop malformed payloads without logging any routing data.
        }
    }
}
