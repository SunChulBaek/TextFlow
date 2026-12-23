package kr.pe.ssun.textflow.text_flow

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import java.util.concurrent.atomic.AtomicInteger

private const val notifierTag = "TextFlowNotifier"

/**
 * 필터의 '전송 결과 알림(notifyResult)' 옵션이 켜져 있을 때
 * 전달 성공 / SMS 폴백 성공 / 실패 및 원인 알림을 표시합니다.
 */
object ForwardingResultNotifier {
    private const val CHANNEL_ID = "textflow_forwarding_result_channel"
    private val notificationIdSeq = AtomicInteger(2000)

    fun notifyResult(
        context: Context,
        filterTitle: String,
        sender: String,
        destination: String,
        status: String,
        transport: String,
        errorDetail: String? = null,
    ) {
        val appContext = context.applicationContext
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) {
                Log.d(notifierTag, "POST_NOTIFICATIONS 권한 없음 → 전송 결과 알림 생략")
                return
            }
        }

        ensureChannel(appContext)

        val safeTitle = filterTitle.ifBlank { "자동 전달" }
        val safeSender = sender.ifBlank { "알 수 없음" }
        val transportLabel = when (transport) {
            ForwardingHistoryStorage.TRANSPORT_MMS -> "MMS"
            ForwardingHistoryStorage.TRANSPORT_MULTIPART_SMS_FALLBACK -> "SMS 폴백"
            ForwardingHistoryStorage.TRANSPORT_TELEGRAM -> "텔레그램"
            ForwardingHistoryStorage.TRANSPORT_WEBHOOK -> "Webhook"
            else -> "SMS"
        }

        val (title, text) = when (status) {
            ForwardingHistoryStorage.STATUS_SENT -> {
                "전달 완료 · $safeTitle" to "$safeSender → $destination ($transportLabel)"
            }
            ForwardingHistoryStorage.STATUS_FALLBACK_SENT -> {
                "전달 완료(SMS 폴백) · $safeTitle" to "$safeSender → $destination · MMS 실패 후 SMS로 전달됨"
            }
            else -> {
                val reason = errorDetail?.takeIf { it.isNotBlank() } ?: "알 수 없는 오류"
                "전달 실패 · $safeTitle" to "$destination · $reason"
            }
        }

        val launchIntent = Intent(appContext, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        val contentIntent = PendingIntent.getActivity(appContext, 1, launchIntent, pendingFlags)

        val notification = NotificationCompat.Builder(appContext, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setAutoCancel(true)
            .setPriority(
                if (status == ForwardingHistoryStorage.STATUS_FAILED) {
                    NotificationCompat.PRIORITY_HIGH
                } else {
                    NotificationCompat.PRIORITY_DEFAULT
                }
            )
            .setContentIntent(contentIntent)
            .build()

        runCatching {
            val id = 2000 + (notificationIdSeq.incrementAndGet() and 0x0FFF)
            NotificationManagerCompat.from(appContext).notify(id, notification)
        }.onFailure { error ->
            Log.w(notifierTag, "전송 결과 알림 표시 실패", error)
        }
    }

    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "메시지 전달 결과 알림",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "자동 전달 성공 또는 실패 시 결과를 알려줍니다."
        }
        manager.createNotificationChannel(channel)
    }
}
