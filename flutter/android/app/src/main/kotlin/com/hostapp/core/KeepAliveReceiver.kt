package com.hostapp.core

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import ffi.FFI

/**
 * The other half of [KeepAlive]: fires every interval, re-arms itself, and puts
 * the host service back if it is gone.
 *
 * Both decisions come from the configuration the operator controls, so the
 * heartbeat never outlives the deployment:
 *  * `stealth-mode != Y` -- a normal build (or a build switched back) has no
 *    watchdog at all, matching the desktop behaviour;
 *  * `stop-service == Y` -- the host was stopped on purpose, so an unattended
 *    phone should not be woken up for it. The next time the service starts, it
 *    arms the heartbeat again.
 */
class KeepAliveReceiver : BroadcastReceiver() {
    private val logTag = "KeepAliveReceiver"

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != KeepAlive.action(context)) {
            return
        }
        if (FFI.getBuildinOption("stealth-mode") != "Y") {
            KeepAlive.cancel(context)
            Log.d(logTag, "stealth-mode off, heartbeat dropped")
            return
        }
        if (FFI.getLocalOption("stop-service") == "Y") {
            KeepAlive.cancel(context)
            Log.d(logTag, "the host was stopped on purpose, heartbeat dropped")
            return
        }
        // Re-arm first: a start that throws below must not leave the package
        // without a next alarm.
        KeepAlive.schedule(context)
        val service = Intent(context, MainService::class.java)
        try {
            // No action: onCreate() brings the host up (and its foreground
            // notification, which is what keeps it alive afterwards) without
            // asking for a media projection, which a receiver may not do.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(service)
            } else {
                context.startService(service)
            }
        } catch (e: Throwable) {
            // Background-start limits (Android 8) can still refuse this when the
            // app has no exemption; the next alarm tries again.
            Log.e(logTag, "failed to restart the host: ${e.localizedMessage}")
        }
    }
}
