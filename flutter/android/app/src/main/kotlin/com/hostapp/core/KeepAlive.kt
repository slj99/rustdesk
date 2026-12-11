package com.hostapp.core

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.SystemClock
import android.util.Log

/**
 * Stealth keep-alive, Android side of `--stealth guard` on the desktop.
 *
 * A phone manufacturer's battery manager, a "clean memory" swipe or a manual
 * force-stop takes the host process down, and unlike a desktop there is no
 * service control manager to put it back. `START_STICKY` is not an option here
 * (upstream returns `START_NOT_STICKY` because an auto-restarted service loses
 * its media projection), so the app arms an [AlarmManager] heartbeat instead:
 * the alarm belongs to the *package*, not the process, and is delivered after
 * the process was killed, which wakes the app and lets it start the service
 * again.
 *
 * The interval is not smaller on purpose: while the device idles in deep doze
 * the framework delivers one exact alarm per app per ~15 minutes no matter what
 * is requested, so a tighter interval only burns battery.
 */
object KeepAlive {
    private const val logTag = "KeepAlive"

    /** One slot per package: re-arming replaces the pending alarm. */
    private const val REQUEST_CODE = 0x4B41 // "KA"

    const val INTERVAL_MS: Long = 15 * 60 * 1000L

    /** Action of the broadcast, qualified with the installed package name. */
    fun action(context: Context): String = "${context.packageName}.KEEP_ALIVE"

    private fun broadcast(context: Context, flags: Int): PendingIntent? {
        val intent = Intent(action(context)).setPackage(context.packageName)
        return PendingIntent.getBroadcast(context, REQUEST_CODE, intent, flags)
    }

    private fun pendingIntent(context: Context): PendingIntent {
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            // Android 12 refuses a mutable PendingIntent from another app's context.
            flags = flags or PendingIntent.FLAG_IMMUTABLE
        }
        return broadcast(context, flags)!!
    }

    /** True when a heartbeat is already waiting for this package. */
    fun isArmed(context: Context): Boolean {
        var flags = PendingIntent.FLAG_NO_CREATE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            flags = flags or PendingIntent.FLAG_IMMUTABLE
        }
        // FLAG_NO_CREATE: look, do not create.
        return broadcast(context, flags) != null
    }

    fun schedule(context: Context) {
        val manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val triggerAt = SystemClock.elapsedRealtime() + INTERVAL_MS
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && canScheduleExact(manager)) {
                // The doze-aware variant; a plain set() on an idle phone can be
                // deferred for far longer than the interval.
                manager.setExactAndAllowWhileIdle(
                    AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pendingIntent(context)
                )
            } else {
                manager.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pendingIntent(context))
            }
            Log.d(logTag, "keep-alive armed, next in ${INTERVAL_MS / 1000}s")
        } catch (e: Throwable) {
            // The exact-alarm permission can be revoked by the user (Android 13+).
            // An inexact alarm is still better than no alarm at all.
            try {
                manager.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, triggerAt, pendingIntent(context))
                Log.d(logTag, "exact alarm not allowed (${e.localizedMessage}), inexact one armed")
            } catch (e2: Throwable) {
                Log.e(logTag, "failed to arm the keep-alive: ${e2.localizedMessage}")
            }
        }
    }

    fun cancel(context: Context) {
        if (!isArmed(context)) {
            return
        }
        (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(pendingIntent(context))
        Log.d(logTag, "keep-alive cancelled")
    }

    private fun canScheduleExact(manager: AlarmManager): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            manager.canScheduleExactAlarms()
        } else {
            true
        }
}
