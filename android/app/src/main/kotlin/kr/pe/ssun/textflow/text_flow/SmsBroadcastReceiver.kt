package kr.pe.ssun.textflow.text_flow

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import android.provider.Telephony
import android.util.Log
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

private const val smsReceiverTag = "TextFlowSmsReceiver"

class SmsBroadcastReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (intent?.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) {
            return
        }
        val appContext = context?.applicationContext ?: return

        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (messages.isEmpty()) {
            return
        }

        // 단일 브로드캐스트 내 PDU들을 발신자 기준으로 묶어 본문을 조합합니다.
        val groupedBySender = LinkedHashMap<String, MutableList<android.telephony.SmsMessage>>()
        messages.forEach { sms ->
            val rawAddress = sms.displayOriginatingAddress
                ?.takeIf { it.isNotBlank() }
                ?: sms.originatingAddress?.takeIf { it.isNotBlank() }
                ?: "알 수 없음"
            groupedBySender.getOrPut(rawAddress) { mutableListOf() }.add(sms)
        }

        if (groupedBySender.size == 1) {
            val (address, senderMessages) = groupedBySender.entries.first()
            val bodyPart = senderMessages.joinToString(separator = "") { sms ->
                sms.displayMessageBody ?: sms.messageBody ?: ""
            }
            val receivedAt = senderMessages.firstOrNull()?.timestampMillis ?: System.currentTimeMillis()
            val pendingResult = goAsync()
            SmsPartBuffer.addPart(appContext, address, bodyPart, receivedAt, pendingResult)
            return
        }

        // 예외적으로 한 인텐트에 여러 발신자가 섞인 경우 각각 독립적으로 처리합니다.
        val pendingResult = goAsync()
        SmsPartBuffer.dispatchBatchImmediately(
            context = appContext,
            entries = groupedBySender.map { (address, senderMessages) ->
                Triple(
                    address,
                    senderMessages.joinToString(separator = "") { sms ->
                        sms.displayMessageBody ?: sms.messageBody ?: ""
                    },
                    senderMessages.firstOrNull()?.timestampMillis ?: System.currentTimeMillis(),
                )
            },
            pendingResult = pendingResult,
        )
    }
}

/**
 * 멀티파트 SMS/LMS가 여러 브로드캐스트로 분할 도착할 때 합쳐서 단일 이벤트로 dispatch합니다.
 * - goAsync()의 PendingResult와 짧은 Partial WakeLock을 유지하여 Doze/백그라운드에서도
 *   1초 합산 타이머와 포워딩이 완료되기 전에 프로세스가 동결되지 않도록 보장합니다.
 * - 메인 스레드가 아닌 전용 백그라운드 스케줄러 스레드에서 실행합니다.
 */
private object SmsPartBuffer {
    private val scheduler = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "TextFlowSmsWorker")
    }
    private val unknownKeySeq = AtomicLong(0L)
    private val lock = Any()

    private val pendingBuffers = mutableMapOf<String, SenderBuffer>()

    private const val DISPATCH_DELAY_MS = 1000L
    private const val MAX_BUFFER_WINDOW_MS = 5000L
    private const val WAKE_LOCK_TIMEOUT_MS = 8000L

    private class SenderBuffer(
        var displayAddress: String,
        val parts: MutableList<String>,
        val firstReceivedAt: Long,
        val bufferedSinceMs: Long,
        var scheduledFuture: ScheduledFuture<*>? = null,
        var pendingResult: BroadcastReceiver.PendingResult? = null,
        var wakeLock: PowerManager.WakeLock? = null,
    )

    fun addPart(
        context: Context,
        address: String,
        bodyPart: String,
        receivedAt: Long,
        pendingResult: BroadcastReceiver.PendingResult?,
    ) {
        val key = buildSenderKey(address)
        val now = System.currentTimeMillis()
        var previousPendingResult: BroadcastReceiver.PendingResult? = null
        var previousWakeLock: PowerManager.WakeLock? = null

        synchronized(lock) {
            val existing = pendingBuffers[key]
            val newWakeLock = acquireShortWakeLock(context)

            if (existing == null) {
                val buffer = SenderBuffer(
                    displayAddress = address,
                    parts = mutableListOf(bodyPart),
                    firstReceivedAt = receivedAt,
                    bufferedSinceMs = now,
                    pendingResult = pendingResult,
                    wakeLock = newWakeLock,
                )
                pendingBuffers[key] = buffer
                buffer.scheduledFuture = scheduler.schedule(
                    { dispatchPending(context, key) },
                    DISPATCH_DELAY_MS,
                    TimeUnit.MILLISECONDS,
                )
            } else {
                existing.scheduledFuture?.cancel(false)
                // 이전 브로드캐스트의 PendingResult는 안전하게 종료하고 최신 PendingResult가 생명주기를 이어받습니다.
                previousPendingResult = existing.pendingResult
                previousWakeLock = existing.wakeLock

                existing.parts.add(bodyPart)
                existing.pendingResult = pendingResult
                existing.wakeLock = newWakeLock

                val elapsed = now - existing.bufferedSinceMs
                val remainingDelay = (MAX_BUFFER_WINDOW_MS - elapsed)
                    .coerceIn(0L, DISPATCH_DELAY_MS)

                existing.scheduledFuture = scheduler.schedule(
                    { dispatchPending(context, key) },
                    remainingDelay,
                    TimeUnit.MILLISECONDS,
                )
            }
        }

        safeFinish(previousPendingResult)
        safeRelease(previousWakeLock)
    }

    fun dispatchBatchImmediately(
        context: Context,
        entries: List<Triple<String, String, Long>>,
        pendingResult: BroadcastReceiver.PendingResult?,
    ) {
        val wakeLock = acquireShortWakeLock(context)
        scheduler.execute {
            try {
                entries.forEach { (address, body, receivedAt) ->
                    processEvent(context, address, body, receivedAt)
                }
            } catch (error: Throwable) {
                Log.e(smsReceiverTag, "Failed to dispatch batched SMS events", error)
            } finally {
                safeFinish(pendingResult)
                safeRelease(wakeLock)
            }
        }
    }

    private fun dispatchPending(context: Context, key: String) {
        val buffer = synchronized(lock) {
            pendingBuffers.remove(key)
        } ?: return

        val address = buffer.displayAddress
        val body = buffer.parts.joinToString(separator = "")
        val receivedAt = buffer.firstReceivedAt

        try {
            processEvent(context, address, body, receivedAt)
        } catch (error: Throwable) {
            Log.e(smsReceiverTag, "Failed to process SMS from $address", error)
        } finally {
            safeFinish(buffer.pendingResult)
            safeRelease(buffer.wakeLock)
        }
    }

    private fun processEvent(
        context: Context,
        address: String,
        body: String,
        receivedAt: Long,
    ) {
        val event = mapOf(
            "messageType" to "sms",
            "address" to address,
            "body" to body,
            "receivedAt" to receivedAt,
        )
        SmsStorage.save(context, event)
        SmsForwardingEngine.forwardIfMatched(context, event)
        SmsEventBridge.dispatch(event)
    }

    private fun buildSenderKey(rawAddress: String): String {
        val trimmed = rawAddress.trim()
        if (trimmed.isEmpty() || trimmed == "알 수 없음") {
            return "unknown_${unknownKeySeq.incrementAndGet()}"
        }
        val normalized = SmsForwardingEngine.normalizeAddressForMatch(trimmed, keepWildcard = false)
        return normalized.ifEmpty { trimmed.lowercase() }
    }

    private fun acquireShortWakeLock(context: Context): PowerManager.WakeLock? {
        return runCatching {
            val powerManager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                ?: return null
            powerManager.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "TextFlow:SmsReceiveWakeLock",
            ).apply {
                setReferenceCounted(false)
                acquire(WAKE_LOCK_TIMEOUT_MS)
            }
        }.getOrNull()
    }

    private fun safeFinish(pendingResult: BroadcastReceiver.PendingResult?) {
        if (pendingResult == null) {
            return
        }
        runCatching { pendingResult.finish() }
            .onFailure { Log.w(smsReceiverTag, "PendingResult.finish() failed", it) }
    }

    private fun safeRelease(wakeLock: PowerManager.WakeLock?) {
        if (wakeLock == null) {
            return
        }
        runCatching {
            if (wakeLock.isHeld) {
                wakeLock.release()
            }
        }
    }
}
