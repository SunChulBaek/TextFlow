package kr.pe.ssun.textflow.text_flow

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

private const val notifListenerTag = "TextFlowNotifListener"

/**
 * 특정 앱의 알림(StatusBarNotification)을 수신하여 필터 조건에 일치하면
 * 기존 SmsForwardingEngine을 통해 전화번호/텔레그램/Webhook으로 포워딩합니다.
 */
class AppNotificationListenerService : NotificationListenerService() {
    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "TextFlowNotifWorker")
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        connectedFlag.set(true)
        Log.i(notifListenerTag, "알림 접근 서비스 연결됨")
    }

    override fun onListenerDisconnected() {
        connectedFlag.set(false)
        Log.w(notifListenerTag, "알림 접근 서비스 연결 해제됨")
        super.onListenerDisconnected()
    }

    override fun onDestroy() {
        connectedFlag.set(false)
        worker.shutdown()
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) {
            return
        }

        val sourcePackage = sbn.packageName?.trim().orEmpty()
        if (sourcePackage.isEmpty() || sourcePackage == packageName) {
            // 자기 앱의 알림(포그라운드 감시 알림, 전송 결과 알림)은 무한 루프 방지를 위해 무시합니다.
            return
        }

        val notification = sbn.notification ?: return
        if (shouldIgnoreNotification(sbn, notification)) {
            return
        }

        val appContext = applicationContext
        if (!SmsForwardingEngine.hasEnabledNotificationFilterForPackage(appContext, sourcePackage)) {
            return
        }

        val title = extractTitle(notification)
        val body = extractBody(notification, fallbackTitle = title)
        if (body.isBlank()) {
            return
        }

        val sbnKey = sbn.key ?: "$sourcePackage:${sbn.id}"
        if (NotificationDedupCache.isDuplicateAndRecord(sourcePackage, sbnKey, title, body)) {
            Log.d(notifListenerTag, "중복 알림 무시 ($sourcePackage, key=$sbnKey)")
            return
        }

        val receivedAt = if (sbn.postTime > 0L) sbn.postTime else System.currentTimeMillis()
        worker.execute {
            runCatching {
                val appName = resolveAppName(appContext, sourcePackage)
                val displaySender = buildDisplaySender(appName, title)
                val event = mapOf(
                    "messageType" to "notification",
                    "packageName" to sourcePackage,
                    "appName" to appName,
                    "title" to title,
                    "address" to displaySender,
                    "body" to body,
                    "receivedAt" to receivedAt,
                )
                Log.i(
                    notifListenerTag,
                    "앱 알림 수신 ($sourcePackage / $displaySender, bodyLen=${body.length})",
                )
                SmsStorage.save(appContext, event)
                SmsForwardingEngine.forwardIfMatched(appContext, event)
                SmsEventBridge.dispatch(event)
            }.onFailure { error ->
                Log.e(notifListenerTag, "앱 알림 포워딩 처리 실패 ($sourcePackage)", error)
            }
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        val key = sbn?.key ?: return
        NotificationDedupCache.clearKey(key)
    }

    private fun shouldIgnoreNotification(
        sbn: StatusBarNotification,
        notification: Notification,
    ): Boolean {
        if (sbn.isOngoing) {
            return true
        }
        val flags = notification.flags
        if ((flags and Notification.FLAG_ONGOING_EVENT) != 0) {
            return true
        }
        if ((flags and Notification.FLAG_FOREGROUND_SERVICE) != 0) {
            return true
        }
        if ((flags and Notification.FLAG_GROUP_SUMMARY) != 0) {
            return true
        }
        return false
    }

    private fun extractTitle(notification: Notification): String {
        val extras = notification.extras ?: return ""
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        if (title.isNotEmpty()) {
            return title
        }
        val bigTitle = extras.getCharSequence(Notification.EXTRA_TITLE_BIG)?.toString()?.trim().orEmpty()
        if (bigTitle.isNotEmpty()) {
            return bigTitle
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val conversationTitle = extras
                .getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)
                ?.toString()
                ?.trim()
                .orEmpty()
            if (conversationTitle.isNotEmpty()) {
                return conversationTitle
            }
        }
        return ""
    }

    private fun extractBody(notification: Notification, fallbackTitle: String): String {
        val extras = notification.extras ?: return fallbackTitle

        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim().orEmpty()
        if (bigText.isNotEmpty()) {
            return bigText
        }

        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        if (text.isNotEmpty()) {
            return text
        }

        val textLines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            ?.mapNotNull { it?.toString()?.trim()?.takeIf { line -> line.isNotEmpty() } }
            .orEmpty()
        if (textLines.isNotEmpty()) {
            return textLines.joinToString("\n")
        }

        val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim().orEmpty()
        if (subText.isNotEmpty()) {
            return subText
        }

        return fallbackTitle
    }

    private fun resolveAppName(context: Context, packageName: String): String {
        return runCatching {
            val pm = context.packageManager
            val appInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getApplicationInfo(packageName, PackageManager.ApplicationInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.getApplicationInfo(packageName, 0)
            }
            pm.getApplicationLabel(appInfo)?.toString()?.trim().orEmpty().ifEmpty { packageName }
        }.getOrDefault(packageName)
    }

    private fun buildDisplaySender(appName: String, title: String): String {
        if (title.isBlank() || title.equals(appName, ignoreCase = true)) {
            return appName
        }
        return "$appName · $title"
    }

    companion object {
        private val connectedFlag = AtomicBoolean(false)

        fun isConnected(): Boolean = connectedFlag.get()

        fun isAccessGranted(context: Context): Boolean {
            return runCatching {
                NotificationManagerCompat
                    .getEnabledListenerPackages(context.applicationContext)
                    .contains(context.packageName)
            }.getOrDefault(false)
        }

        fun requestRebindIfNeeded(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
                return
            }
            if (!isAccessGranted(context) || isConnected()) {
                return
            }
            runCatching {
                requestRebind(ComponentName(context.applicationContext, AppNotificationListenerService::class.java))
            }.onFailure { error ->
                Log.w(notifListenerTag, "알림 리스너 재바인딩 요청 실패", error)
            }
        }
    }
}

/**
 * 동일한 알림이 시스템/앱에 의해 짧은 시간 내에 중복 게시될 때 중복 포워딩을 방지합니다.
 */
private object NotificationDedupCache {
    private const val DEDUP_WINDOW_MS = 3_000L
    private const val MAX_ENTRIES = 64

    private data class Entry(
        val fingerprint: String,
        val postedAtMs: Long,
    )

    private val lock = Any()
    private val entriesByKey = LinkedHashMap<String, Entry>()

    fun isDuplicateAndRecord(
        packageName: String,
        sbnKey: String,
        title: String,
        body: String,
    ): Boolean {
        val now = System.currentTimeMillis()
        val fingerprint = "$packageName\u0000$title\u0000$body"
        synchronized(lock) {
            pruneExpiredLocked(now)
            val existing = entriesByKey[sbnKey]
            if (existing != null &&
                existing.fingerprint == fingerprint &&
                now - existing.postedAtMs < DEDUP_WINDOW_MS
            ) {
                return true
            }
            entriesByKey[sbnKey] = Entry(fingerprint = fingerprint, postedAtMs = now)
            while (entriesByKey.size > MAX_ENTRIES) {
                val oldestKey = entriesByKey.entries.firstOrNull()?.key ?: break
                entriesByKey.remove(oldestKey)
            }
            return false
        }
    }

    fun clearKey(sbnKey: String) {
        synchronized(lock) {
            entriesByKey.remove(sbnKey)
        }
    }

    private fun pruneExpiredLocked(nowMs: Long) {
        val cutoff = nowMs - DEDUP_WINDOW_MS
        val iterator = entriesByKey.entries.iterator()
        while (iterator.hasNext()) {
            if (iterator.next().value.postedAtMs < cutoff) {
                iterator.remove()
            }
        }
    }
}
