package com.radiocn.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat

/**
 * 纯保活用的前台服务：让 WebView 所在进程在息屏后不被回收，
 * 顺带在通知栏放一个播放/暂停按钮。
 */
class PlaybackService : Service() {

    companion object {
        private const val CHANNEL = "radio_playback"
        private const val NOTIF_ID = 1001

        /** Activity 挂上来的回调，通知栏点按钮时反过来操作网页 */
        var onCommand: ((String) -> Unit)? = null

        fun update(ctx: Context, name: String, playing: Boolean) {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIF_ID, build(ctx, name, playing))
        }

        private fun build(ctx: Context, name: String, playing: Boolean): Notification {
            val open = PendingIntent.getActivity(
                ctx, 0, Intent(ctx, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            val toggle = PendingIntent.getService(
                ctx, 1,
                Intent(ctx, PlaybackService::class.java).setAction("toggle"),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            return NotificationCompat.Builder(ctx, CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_radio)
                .setContentTitle(if (name.isBlank()) "收音机" else name)
                .setContentText(if (playing) "正在播放" else "已暂停")
                .setOngoing(playing)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setContentIntent(open)
                .addAction(0, if (playing) "暂停" else "播放", toggle)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .build()
        }
    }

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "播放控制", NotificationManager.IMPORTANCE_LOW)
            )
        }
        startForeground(NOTIF_ID, build(this, "", false))
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "toggle") onCommand?.invoke("toggle")
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
