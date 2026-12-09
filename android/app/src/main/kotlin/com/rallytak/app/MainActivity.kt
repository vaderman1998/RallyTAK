package com.rallytak.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import kotlin.system.exitProcess
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tandemtak/platform")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Without this lock Android filters inbound UDP multicast
                    // on WiFi, so mesh SA from other TAK devices never arrives.
                    "acquireMulticastLock" -> {
                        if (multicastLock == null) {
                            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                            multicastLock = wifi.createMulticastLock("tandemtak-mesh-sa").apply {
                                setReferenceCounted(false)
                            }
                        }
                        multicastLock?.acquire()
                        result.success(true)
                    }
                    "releaseMulticastLock" -> {
                        multicastLock?.let { if (it.isHeld) it.release() }
                        result.success(true)
                    }
                    "keepScreenOn" -> {
                        if (call.arguments == true) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(true)
                    }
                    "showRunningNotification" -> {
                        val args = call.arguments as? Map<*, *>
                        showRunningNotification(
                            args?.get("title") as? String ?: "RallyTAK is running",
                            args?.get("text") as? String ?: "",
                        )
                        result.success(true)
                    }
                    // Closes the app for good: off the recents list, and the
                    // process ended so nothing keeps running.
                    "exitApp" -> {
                        result.success(true)
                        multicastLock?.let { if (it.isHeld) it.release() }
                        finishAndRemoveTask()
                        Handler(Looper.getMainLooper()).postDelayed({ exitProcess(0) }, 400)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * Puts our own notification in place of the location plugin's. The plugin
     * posts its one on a channel Android treats as blocked, so the phone
     * shows its own stand-in that only leads to the app's system settings.
     * Posting under the same id replaces it with one that opens the app.
     */
    private fun showRunningNotification(title: String, text: String) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channelId = "rallytak_running"
        val open = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val tap = PendingIntent.getActivity(
            this, 0, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val icon = resources.getIdentifier("ic_stat_tandem", "drawable", packageName)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(channelId, "Running in the background", NotificationManager.IMPORTANCE_LOW)
                    .apply { setShowBadge(false) })
            Notification.Builder(this, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(if (icon != 0) icon else applicationInfo.icon)
            .setContentIntent(tap)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .build()
        // The id the location plugin's foreground service uses.
        manager.notify(75415, notification)
    }

    override fun onDestroy() {
        multicastLock?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }
}
