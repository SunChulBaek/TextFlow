package kr.pe.ssun.textflow.text_flow

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import java.util.concurrent.atomic.AtomicBoolean

private const val monitorServiceTag = "TextFlowMonitorService"

object MonitorServicePrefs {
    private const val PREFS_NAME = "textflow_monitor_service_prefs"
    private const val KEY_ENABLED = "monitor_service_enabled"

    fun isEnabled(context: Context): Boolean {
        return context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_ENABLED, false)
    }

    fun setEnabled(context: Context, enabled: Boolean) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ENABLED, enabled)
            .apply()
    }
}

/**
 * 백그라운드 SMS/MMS 수신 안정성을 높이기 위한 경량 Foreground Service.
 * - 앱 프로세스가 Doze / 제조사 절전 정책에 의해 즉시 동결되는 것을 방지합니다.
 * - content://mms-sms 에 ContentObserver를 등록해, WAP_PUSH 수신 후 다운로드가 오래 걸린
 *   MMS/LMS도 DB 기록 완료 시점에 즉시 포착해 포워딩합니다.
 */
class SmsMonitorService : Service() {
    private var observerThread: HandlerThread? = null
    private var observerHandler: Handler? = null
    private var mmsObserver: ContentObserver? = null

    private val checkMmsRunnable = Runnable {
        runCatching {
            val processed = MmsInboxProcessor.processNewMmsMessages(applicationContext)
            if (processed > 0) {
                Log.i(monitorServiceTag, "ContentObserver가 지연 수신 MMS ${processed}건 처리 완료")
            }
        }.onFailure { error ->
            Log.e(monitorServiceTag, "ContentObserver MMS 처리 중 오류", error)
        }
    }

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
        startAsForeground()
        runningFlag.set(true)

        val thread = HandlerThread("TextFlowMmsObserver").apply { start() }
        val handler = Handler(thread.looper)
        observerThread = thread
        observerHandler = handler

        // 서비스 시작 시 현재 inbox 기준으로 워터마크를 초기화하여 기존 구형 MMS 오발송을 방지합니다.
        handler.post {
            MmsInboxProcessor.seedWatermarkIfNeeded(applicationContext)
        }

        val observer = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) {
                onChange(selfChange, null)
            }

            override fun onChange(selfChange: Boolean, uri: Uri?) {
                handler.removeCallbacks(checkMmsRunnable)
                handler.postDelayed(checkMmsRunnable, OBSERVER_DEBOUNCE_MS)
            }
        }
        mmsObserver = observer

        runCatching {
            contentResolver.registerContentObserver(
                Uri.parse("content://mms-sms"),
                true,
                observer,
            )
            Log.i(monitorServiceTag, "백그라운드 감지 서비스 시작 및 MMS ContentObserver 등록 완료")
        }.onFailure { error ->
            Log.e(monitorServiceTag, "ContentObserver 등록 실패", error)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startAsForeground()
        runningFlag.set(true)
        return START_STICKY
    }

    override fun onDestroy() {
        runningFlag.set(false)
        observerHandler?.removeCallbacks(checkMmsRunnable)
        mmsObserver?.let { observer ->
            runCatching { contentResolver.unregisterContentObserver(observer) }
        }
        mmsObserver = null
        observerThread?.quitSafely()
        observerThread = null
        observerHandler = null
        Log.i(monitorServiceTag, "백그라운드 감지 서비스 종료")
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "메시지 자동 전달 감시",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "백그라운드에서 SMS/MMS 수신을 안정적으로 감지하기 위한 상시 알림입니다."
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun startAsForeground() {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
        val contentIntent = PendingIntent.getActivity(this, 0, launchIntent, pendingFlags)

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("TextFlow 메시지 감지 중")
            .setContentText("수신된 SMS/MMS 자동 전달을 대기하고 있습니다.")
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(contentIntent)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "textflow_monitor_channel"
        private const val NOTIFICATION_ID = 1001
        private const val OBSERVER_DEBOUNCE_MS = 500L

        private val runningFlag = AtomicBoolean(false)

        fun isRunning(): Boolean = runningFlag.get()

        fun start(context: Context) {
            val appContext = context.applicationContext
            val intent = Intent(appContext, SmsMonitorService::class.java)
            ContextCompat.startForegroundService(appContext, intent)
        }

        fun stop(context: Context) {
            val appContext = context.applicationContext
            appContext.stopService(Intent(appContext, SmsMonitorService::class.java))
        }
    }
}
