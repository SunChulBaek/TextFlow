package kr.pe.ssun.textflow.text_flow

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Telephony
import android.telephony.SmsManager
import android.telephony.SubscriptionManager
import android.util.Log
import androidx.core.content.FileProvider
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

private const val mmsSendTag = "TextFlowMms"
private const val FILE_PROVIDER_AUTHORITY = "kr.pe.ssun.textflow.text_flow.fileprovider"
private const val STALE_PDU_MAX_AGE_MS = 10 * 60 * 1000L // 10분 이상 지난 잔여 PDU만 정리

/**
 * SMS/LMS 전송 담당.
 * - 단문(단일 SMS 범위 이내)은 sendTextMessage로 발송합니다.
 * - 장문(LMS)은 MMS PDU를 조립해 sendMultimediaMessage로 발송하여 국내 통신사의
 *   멀티파트 SMS 분리 수신 문제를 방지합니다.
 * - 동기/비동기(sentIntent) MMS 실패 시 멀티파트 SMS로 자동 폴백하며,
 *   전송 이력 및 결과 알림을 메타데이터 기반으로 추적합니다.
 */
object MmsSender {
    private val requestCodeSeq = AtomicInteger(1000)

    fun send(
        context: Context,
        destination: String,
        body: String,
        metadata: ForwardingMetadata? = null,
    ) {
        val appContext = context.applicationContext
        val smsManager = getSmsManager(appContext)
        val parts = smsManager.divideMessage(body)

        if (parts.size <= 1) {
            if (metadata?.keepHistory == true) {
                ForwardingHistoryStorage.recordPending(
                    context = appContext,
                    id = metadata.recordId,
                    filterTitle = metadata.filterTitle,
                    messageType = metadata.messageType,
                    sender = metadata.sender,
                    destination = destination,
                    body = body,
                    transport = ForwardingHistoryStorage.TRANSPORT_SMS,
                )
            }

            runCatching {
                val sentIntent = createSmsSentPendingIntent(
                    context = appContext,
                    destination = destination,
                    isFallback = false,
                    partIndex = 0,
                    partCount = 1,
                    metadata = metadata,
                )
                smsManager.sendTextMessage(destination, null, body, sentIntent, null)
            }.onFailure { error ->
                val reason = "SMS 동기 발송 예외: ${error.message ?: error.javaClass.simpleName}"
                Log.e(mmsSendTag, "$reason ($destination)", error)
                recordImmediateFailure(
                    context = appContext,
                    destination = destination,
                    transport = ForwardingHistoryStorage.TRANSPORT_SMS,
                    reason = reason,
                    metadata = metadata,
                )
            }
            return
        }

        if (metadata?.keepHistory == true) {
            ForwardingHistoryStorage.recordPending(
                context = appContext,
                id = metadata.recordId,
                filterTitle = metadata.filterTitle,
                messageType = metadata.messageType,
                sender = metadata.sender,
                destination = destination,
                body = body,
                transport = ForwardingHistoryStorage.TRANSPORT_MMS,
            )
        }

        // 단일 SMS 한도 초과 → MMS로 발송하여 수신측 분리 방지
        runCatching {
            sendAsMms(appContext, smsManager, destination, body, metadata)
        }.onFailure { error ->
            val reason = "MMS 동기 실패(${error.message ?: error.javaClass.simpleName}) → SMS 폴백"
            Log.e(mmsSendTag, "$reason ($destination)", error)
            if (metadata?.keepHistory == true) {
                ForwardingHistoryStorage.updateStatus(
                    context = appContext,
                    id = metadata.recordId,
                    status = ForwardingHistoryStorage.STATUS_PENDING,
                    transport = ForwardingHistoryStorage.TRANSPORT_MULTIPART_SMS_FALLBACK,
                    errorDetail = reason,
                )
            }
            sendMultipartSmsFallback(appContext, destination, body, metadata)
        }
    }

    internal fun sendMultipartSmsFallback(
        context: Context,
        destination: String,
        body: String,
        metadata: ForwardingMetadata? = null,
    ) {
        val appContext = context.applicationContext
        val smsManager = getSmsManager(appContext)
        val parts = ArrayList(smsManager.divideMessage(body))
        if (parts.isEmpty()) {
            val reason = "멀티파트 SMS 폴백 실패: 분할된 메시지 파트 없음"
            Log.w(mmsSendTag, "$reason ($destination)")
            recordImmediateFailure(
                context = appContext,
                destination = destination,
                transport = ForwardingHistoryStorage.TRANSPORT_MULTIPART_SMS_FALLBACK,
                reason = reason,
                metadata = metadata,
            )
            return
        }

        val sentIntents = ArrayList<PendingIntent>(parts.size)
        for (index in parts.indices) {
            sentIntents.add(
                createSmsSentPendingIntent(
                    context = appContext,
                    destination = destination,
                    isFallback = true,
                    partIndex = index,
                    partCount = parts.size,
                    metadata = metadata,
                )
            )
        }

        runCatching {
            smsManager.sendMultipartTextMessage(destination, null, parts, sentIntents, null)
            Log.i(mmsSendTag, "멀티파트 SMS 폴백 발송 요청 완료 ($destination, parts=${parts.size})")
        }.onFailure { error ->
            val reason = "멀티파트 SMS 폴백 동기 실패: ${error.message ?: error.javaClass.simpleName}"
            Log.e(mmsSendTag, "$reason ($destination)", error)
            recordImmediateFailure(
                context = appContext,
                destination = destination,
                transport = ForwardingHistoryStorage.TRANSPORT_MULTIPART_SMS_FALLBACK,
                reason = reason,
                metadata = metadata,
            )
        }
    }

    private fun recordImmediateFailure(
        context: Context,
        destination: String,
        transport: String,
        reason: String,
        metadata: ForwardingMetadata?,
    ) {
        if (metadata?.keepHistory == true) {
            ForwardingHistoryStorage.updateStatus(
                context = context,
                id = metadata.recordId,
                status = ForwardingHistoryStorage.STATUS_FAILED,
                transport = transport,
                errorDetail = reason,
            )
        }
        if (metadata?.notifyResult == true) {
            ForwardingResultNotifier.notifyResult(
                context = context,
                filterTitle = metadata.filterTitle,
                sender = metadata.sender,
                destination = destination,
                status = ForwardingHistoryStorage.STATUS_FAILED,
                transport = transport,
                errorDetail = reason,
            )
        }
        ForwardingRunTracker.markTargetFinished(metadata?.runId, success = false)
    }

    private fun sendAsMms(
        context: Context,
        smsManager: SmsManager,
        destination: String,
        body: String,
        metadata: ForwardingMetadata?,
    ) {
        val pdu = buildMmsPdu(destination, body)
        val pduFile = writePduFile(context, pdu)
        val contentUri = FileProvider.getUriForFile(context, FILE_PROVIDER_AUTHORITY, pduFile)

        grantReadPermissionForMms(context, contentUri)

        val sentIntent = createMmsSentPendingIntent(
            context = context,
            destination = destination,
            body = body,
            pduFilePath = pduFile.absolutePath,
            contentUri = contentUri,
            metadata = metadata,
        )

        smsManager.sendMultimediaMessage(
            context,
            contentUri,
            null,  // locationUrl: APN 설정에서 자동 사용
            null,  // configOverrides
            sentIntent,
        )
        Log.i(mmsSendTag, "MMS 발송 요청 완료 ($destination, pduBytes=${pdu.size}, file=${pduFile.name})")
    }

    private fun getSmsManager(context: Context): SmsManager {
        val defaultSubId = SubscriptionManager.getDefaultSmsSubscriptionId()
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val manager = context.getSystemService(SmsManager::class.java)
            if (defaultSubId != SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                manager.createForSubscriptionId(defaultSubId)
            } else {
                manager
            }
        } else {
            @Suppress("DEPRECATION")
            if (defaultSubId != SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                SmsManager.getSmsManagerForSubscriptionId(defaultSubId)
            } else {
                SmsManager.getDefault()
            }
        }
    }

    private fun grantReadPermissionForMms(context: Context, contentUri: Uri) {
        val targetPackages = linkedSetOf("com.android.mms.service")
        runCatching {
            Telephony.Sms.getDefaultSmsPackage(context)
        }.getOrNull()?.takeIf { it.isNotBlank() }?.let { targetPackages.add(it) }

        targetPackages.forEach { packageName ->
            runCatching {
                context.grantUriPermission(
                    packageName,
                    contentUri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
        }
    }

    private fun writePduFile(context: Context, pdu: ByteArray): File {
        val dir = File(context.cacheDir, "mms_send").also { it.mkdirs() }
        val cutoff = System.currentTimeMillis() - STALE_PDU_MAX_AGE_MS
        // 진행 중인 다른 MMS 전송 파일을 지우지 않도록 오래된 잔여 파일만 정리합니다.
        dir.listFiles()?.forEach { existing ->
            if (existing.lastModified() < cutoff) {
                existing.delete()
            }
        }
        val uniqueName = "send_${System.currentTimeMillis()}_${UUID.randomUUID()}.mms"
        return File(dir, uniqueName).also { it.writeBytes(pdu) }
    }

    private fun createMmsSentPendingIntent(
        context: Context,
        destination: String,
        body: String,
        pduFilePath: String,
        contentUri: Uri,
        metadata: ForwardingMetadata?,
    ): PendingIntent {
        val intent = Intent(context, MessageSentReceiver::class.java).apply {
            action = MessageSentReceiver.ACTION_MMS_SENT
            putExtra(MessageSentReceiver.EXTRA_DESTINATION, destination)
            // Binder 트랜잭션 크기 한도를 넘지 않는 범위에서 폴백용 본문을 함께 전달합니다.
            if (body.length <= 16_000) {
                putExtra(MessageSentReceiver.EXTRA_BODY, body)
                putExtra(MessageSentReceiver.EXTRA_FALLBACK_ALLOWED, true)
            } else {
                putExtra(MessageSentReceiver.EXTRA_FALLBACK_ALLOWED, false)
            }
            putExtra(MessageSentReceiver.EXTRA_PDU_FILE_PATH, pduFilePath)
            putExtra(MessageSentReceiver.EXTRA_CONTENT_URI, contentUri.toString())
            putMetadataExtras(this, metadata)
        }

        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
        return PendingIntent.getBroadcast(
            context,
            nextRequestCode(),
            intent,
            flags,
        )
    }

    private fun createSmsSentPendingIntent(
        context: Context,
        destination: String,
        isFallback: Boolean,
        partIndex: Int,
        partCount: Int,
        metadata: ForwardingMetadata?,
    ): PendingIntent {
        val intent = Intent(context, MessageSentReceiver::class.java).apply {
            action = MessageSentReceiver.ACTION_SMS_SENT
            putExtra(MessageSentReceiver.EXTRA_DESTINATION, destination)
            putExtra(MessageSentReceiver.EXTRA_IS_FALLBACK, isFallback)
            putExtra(MessageSentReceiver.EXTRA_PART_INDEX, partIndex)
            putExtra(MessageSentReceiver.EXTRA_PART_COUNT, partCount)
            putMetadataExtras(this, metadata)
        }

        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
        return PendingIntent.getBroadcast(
            context,
            nextRequestCode(),
            intent,
            flags,
        )
    }

    private fun putMetadataExtras(intent: Intent, metadata: ForwardingMetadata?) {
        if (metadata == null) {
            return
        }
        intent.putExtra(MessageSentReceiver.EXTRA_RECORD_ID, metadata.recordId)
        intent.putExtra(MessageSentReceiver.EXTRA_RUN_ID, metadata.runId)
        intent.putExtra(MessageSentReceiver.EXTRA_FILTER_TITLE, metadata.filterTitle)
        intent.putExtra(MessageSentReceiver.EXTRA_MESSAGE_TYPE, metadata.messageType)
        intent.putExtra(MessageSentReceiver.EXTRA_SENDER, metadata.sender)
        intent.putExtra(MessageSentReceiver.EXTRA_KEEP_HISTORY, metadata.keepHistory)
        intent.putExtra(MessageSentReceiver.EXTRA_NOTIFY_RESULT, metadata.notifyResult)
    }

    private fun nextRequestCode(): Int {
        return requestCodeSeq.incrementAndGet() and 0x7FFFFFFF
    }

    /**
     * WAP/MMS M-Send.req PDU를 조립한다.
     *
     * 참조 규격: OMA MMS Encapsulation Specification v1.3, WAP-230-WSP
     *
     * PDU 구조:
     *   8C 80            X-Mms-Message-Type: m-send-req
     *   98 [txn-id] 00   X-Mms-Transaction-ID
     *   8D 92            X-Mms-MMS-Version: 1.2
     *   89 01 81         From: Insert-address-token (발신 번호는 통신사 MMSC가 삽입)
     *   97 [to] 00       To: <번호>/TYPE=PLMN
     *   84 A3            Content-Type: application/vnd.wap.multipart.mixed
     *   [multipart body]
     */
    private fun buildMmsPdu(destination: String, body: String): ByteArray {
        val out = ByteArrayOutputStream()

        // X-Mms-Message-Type: m-send-req
        out.write(0x8C)
        out.write(0x80)

        // X-Mms-Transaction-ID (text-string)
        out.write(0x98)
        val txnId = "tf-${System.currentTimeMillis()}-${UUID.randomUUID().toString().take(8)}"
        writeTextString(out, txnId)

        // X-Mms-MMS-Version: 1.2  (short-integer: 0x12 | 0x80 = 0x92)
        out.write(0x8D)
        out.write(0x92)

        // From: Insert-address-token (0x89, value-length=0x01, insert-address-token=0x81)
        out.write(0x89)
        out.write(0x01)
        out.write(0x81)

        // To: <번호>/TYPE=PLMN  (text-string)
        out.write(0x97)
        writeTextString(out, "$destination/TYPE=PLMN")

        // Content-Type: application/vnd.wap.multipart.mixed
        // WAP Content Type 0x23 → short-integer: 0x23 | 0x80 = 0xA3
        out.write(0x84)
        out.write(0xA3)

        // --- Multipart body ---
        val bodyBytes = body.toByteArray(Charsets.UTF_8)

        // 파트 Content-Type 헤더: text/plain; charset=utf-8
        //   value-length : 0x04  (이하 4바이트)
        //   text/plain   : 0x83  (well-known type 0x03 | 0x80)
        //   charset 토큰 : 0x81  (well-known param 0x01 | 0x80)
        //   long-int len : 0x01  (이하 1바이트)
        //   UTF-8 MIB    : 0x6A  (IANA charset 106)
        val partContentType = byteArrayOf(0x04, 0x83.toByte(), 0x81.toByte(), 0x01, 0x6A)

        writeUintVar(out, 1)                      // 파트 수 = 1
        writeUintVar(out, partContentType.size)   // 파트 헤더 길이
        writeUintVar(out, bodyBytes.size)          // 파트 데이터 길이
        out.write(partContentType)                 // 파트 헤더
        out.write(bodyBytes)                       // 파트 데이터 (UTF-8)

        return out.toByteArray()
    }

    /** WSP text-string: ASCII 바이트 + null 종료자 */
    private fun writeTextString(out: ByteArrayOutputStream, text: String) {
        out.write(text.toByteArray(Charsets.US_ASCII))
        out.write(0x00)
    }

    /** WSP uintvar (variable-length unsigned integer) */
    private fun writeUintVar(out: ByteArrayOutputStream, value: Int) {
        val bytes = mutableListOf<Int>()
        var remaining = value
        bytes.add(remaining and 0x7F)
        remaining = remaining ushr 7
        while (remaining > 0) {
            bytes.add((remaining and 0x7F) or 0x80)
            remaining = remaining ushr 7
        }
        bytes.reversed().forEach { out.write(it) }
    }
}
