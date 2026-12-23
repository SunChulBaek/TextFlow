package kr.pe.ssun.textflow.text_flow

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.telephony.SmsManager
import android.util.Log
import java.io.File
import java.util.Collections
import java.util.concurrent.Executors

private const val sentReceiverTag = "TextFlowSentReceiver"

/**
 * SMS/MMS 비동기 발송 결과(sentIntent)를 수신하여:
 * 1) 완료된 MMS 임시 PDU 파일 및 URI 권한을 안전하게 정리합니다.
 * 2) MMS가 비동기로 실패한 경우 멀티파트 SMS로 자동 폴백합니다.
 * 3) 전송 이력(ForwardingHistoryStorage)의 최종 상태·실패 사유를 갱신하고
 *    필요 시 전송 결과 알림(ForwardingResultNotifier)을 표시합니다.
 */
class MessageSentReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val appContext = context?.applicationContext ?: return
        val action = intent?.action ?: return

        when (action) {
            ACTION_MMS_SENT -> handleMmsSent(appContext, intent)
            ACTION_SMS_SENT -> handleSmsSent(appContext, intent)
        }
    }

    private fun handleMmsSent(context: Context, intent: Intent) {
        val destination = intent.getStringExtra(EXTRA_DESTINATION).orEmpty()
        val body = intent.getStringExtra(EXTRA_BODY).orEmpty()
        val pduFilePath = intent.getStringExtra(EXTRA_PDU_FILE_PATH)
        val contentUriStr = intent.getStringExtra(EXTRA_CONTENT_URI)
        val fallbackAllowed = intent.getBooleanExtra(EXTRA_FALLBACK_ALLOWED, false)
        val metadata = extractMetadata(intent)
        val code = resultCode
        val httpStatus = intent.getIntExtra(SmsManager.EXTRA_MMS_HTTP_STATUS, -1)

        val pendingResult = goAsync()
        executor.execute {
            try {
                cleanupPduArtifacts(context, pduFilePath, contentUriStr)

                if (code == Activity.RESULT_OK) {
                    Log.i(sentReceiverTag, "MMS 발송 성공 ($destination)")
                    if (metadata?.keepHistory == true) {
                        ForwardingHistoryStorage.updateStatus(
                            context = context,
                            id = metadata.recordId,
                            status = ForwardingHistoryStorage.STATUS_SENT,
                            transport = ForwardingHistoryStorage.TRANSPORT_MMS,
                        )
                    }
                    if (metadata?.notifyResult == true) {
                        ForwardingResultNotifier.notifyResult(
                            context = context,
                            filterTitle = metadata.filterTitle,
                            sender = metadata.sender,
                            destination = destination,
                            status = ForwardingHistoryStorage.STATUS_SENT,
                            transport = ForwardingHistoryStorage.TRANSPORT_MMS,
                        )
                    }
                    ForwardingRunTracker.markTargetFinished(metadata?.runId, success = true)
                    return@execute
                }

                val detail = buildString {
                    append("${mmsErrorName(code)}($code)")
                    if (httpStatus > 0) {
                        append(", http=$httpStatus")
                    }
                }
                Log.e(sentReceiverTag, "MMS 비동기 발송 실패 ($destination): $detail")

                if (fallbackAllowed && destination.isNotBlank() && body.isNotBlank()) {
                    Log.w(sentReceiverTag, "MMS 실패 → 멀티파트 SMS로 자동 폴백 ($destination)")
                    if (metadata?.keepHistory == true) {
                        ForwardingHistoryStorage.updateStatus(
                            context = context,
                            id = metadata.recordId,
                            status = ForwardingHistoryStorage.STATUS_PENDING,
                            transport = ForwardingHistoryStorage.TRANSPORT_MULTIPART_SMS_FALLBACK,
                            errorDetail = "MMS 실패($detail) → SMS 폴백 진행",
                        )
                    }
                    MmsSender.sendMultipartSmsFallback(context, destination, body, metadata)
                } else {
                    if (metadata?.keepHistory == true) {
                        ForwardingHistoryStorage.updateStatus(
                            context = context,
                            id = metadata.recordId,
                            status = ForwardingHistoryStorage.STATUS_FAILED,
                            transport = ForwardingHistoryStorage.TRANSPORT_MMS,
                            errorDetail = detail,
                        )
                    }
                    if (metadata?.notifyResult == true) {
                        ForwardingResultNotifier.notifyResult(
                            context = context,
                            filterTitle = metadata.filterTitle,
                            sender = metadata.sender,
                            destination = destination,
                            status = ForwardingHistoryStorage.STATUS_FAILED,
                            transport = ForwardingHistoryStorage.TRANSPORT_MMS,
                            errorDetail = detail,
                        )
                    }
                    ForwardingRunTracker.markTargetFinished(metadata?.runId, success = false)
                }
            } catch (error: Throwable) {
                Log.e(sentReceiverTag, "MMS 발송 결과 처리 중 오류 ($destination)", error)
            } finally {
                runCatching { pendingResult.finish() }
            }
        }
    }

    private fun handleSmsSent(context: Context, intent: Intent) {
        val destination = intent.getStringExtra(EXTRA_DESTINATION).orEmpty()
        val isFallback = intent.getBooleanExtra(EXTRA_IS_FALLBACK, false)
        val partIndex = intent.getIntExtra(EXTRA_PART_INDEX, 0)
        val partCount = intent.getIntExtra(EXTRA_PART_COUNT, 1)
        val metadata = extractMetadata(intent)
        val code = resultCode
        val errorCode = intent.getIntExtra("errorCode", -1)
        val label = if (isFallback) "폴백 SMS" else "SMS"
        val transport = if (isFallback) {
            ForwardingHistoryStorage.TRANSPORT_MULTIPART_SMS_FALLBACK
        } else {
            ForwardingHistoryStorage.TRANSPORT_SMS
        }

        val pendingResult = goAsync()
        executor.execute {
            try {
                if (code == Activity.RESULT_OK) {
                    Log.i(sentReceiverTag, "$label 발송 성공 ($destination, part=${partIndex + 1}/$partCount)")
                    val isLastPart = partIndex >= partCount - 1
                    if (isLastPart) {
                        val finalStatus = if (isFallback) {
                            ForwardingHistoryStorage.STATUS_FALLBACK_SENT
                        } else {
                            ForwardingHistoryStorage.STATUS_SENT
                        }
                        val hadPartFailure = metadata != null && failedRecordIds.remove(metadata.recordId)
                        if (metadata?.keepHistory == true) {
                            ForwardingHistoryStorage.updateStatus(
                                context = context,
                                id = metadata.recordId,
                                status = finalStatus,
                                transport = transport,
                                preserveFailure = true,
                            )
                        }
                        if (metadata?.notifyResult == true && !hadPartFailure) {
                            ForwardingResultNotifier.notifyResult(
                                context = context,
                                filterTitle = metadata.filterTitle,
                                sender = metadata.sender,
                                destination = destination,
                                status = finalStatus,
                                transport = transport,
                            )
                        }
                        if (metadata != null && markProgressCompletedOnce(metadata.recordId)) {
                            ForwardingRunTracker.markTargetFinished(metadata.runId, success = !hadPartFailure)
                        }
                    }
                    return@execute
                }

                val detail = buildString {
                    append("${smsErrorName(code)}($code)")
                    if (errorCode >= 0) {
                        append(", radioError=$errorCode")
                    }
                    if (partCount > 1) {
                        append(" [part ${partIndex + 1}/$partCount]")
                    }
                }
                Log.e(sentReceiverTag, "$label 발송 실패 ($destination): $detail")

                val firstFailureForRecord = metadata == null || recordFailedOnce(metadata.recordId)
                if (metadata?.keepHistory == true) {
                    ForwardingHistoryStorage.updateStatus(
                        context = context,
                        id = metadata.recordId,
                        status = ForwardingHistoryStorage.STATUS_FAILED,
                        transport = transport,
                        errorDetail = detail,
                    )
                }
                if (metadata?.notifyResult == true && firstFailureForRecord) {
                    ForwardingResultNotifier.notifyResult(
                        context = context,
                        filterTitle = metadata.filterTitle,
                        sender = metadata.sender,
                        destination = destination,
                        status = ForwardingHistoryStorage.STATUS_FAILED,
                        transport = transport,
                        errorDetail = detail,
                    )
                }
                if (metadata != null && partIndex >= partCount - 1 && markProgressCompletedOnce(metadata.recordId)) {
                    ForwardingRunTracker.markTargetFinished(metadata.runId, success = false)
                }
            } catch (error: Throwable) {
                Log.e(sentReceiverTag, "$label 발송 결과 처리 중 오류 ($destination)", error)
            } finally {
                runCatching { pendingResult.finish() }
            }
        }
    }

    private fun extractMetadata(intent: Intent): ForwardingMetadata? {
        val recordId = intent.getStringExtra(EXTRA_RECORD_ID) ?: return null
        return ForwardingMetadata(
            recordId = recordId,
            runId = intent.getStringExtra(EXTRA_RUN_ID).orEmpty(),
            filterTitle = intent.getStringExtra(EXTRA_FILTER_TITLE).orEmpty(),
            messageType = intent.getStringExtra(EXTRA_MESSAGE_TYPE) ?: "sms",
            sender = intent.getStringExtra(EXTRA_SENDER) ?: "알 수 없음",
            keepHistory = intent.getBooleanExtra(EXTRA_KEEP_HISTORY, true),
            notifyResult = intent.getBooleanExtra(EXTRA_NOTIFY_RESULT, true),
        )
    }

    private fun markProgressCompletedOnce(recordId: String): Boolean {
        synchronized(completedProgressRecordIds) {
            if (completedProgressRecordIds.size > 100) {
                completedProgressRecordIds.clear()
            }
            return completedProgressRecordIds.add(recordId)
        }
    }

    private fun recordFailedOnce(recordId: String): Boolean {
        synchronized(failedRecordIds) {
            if (failedRecordIds.size > 100) {
                failedRecordIds.clear()
            }
            return failedRecordIds.add(recordId)
        }
    }

    private fun cleanupPduArtifacts(context: Context, pduFilePath: String?, contentUriStr: String?) {
        if (!contentUriStr.isNullOrBlank()) {
            runCatching {
                context.revokeUriPermission(
                    Uri.parse(contentUriStr),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
        }
        if (!pduFilePath.isNullOrBlank()) {
            runCatching {
                val file = File(pduFilePath)
                if (file.exists()) {
                    file.delete()
                }
            }
        }
    }

    private fun smsErrorName(code: Int): String = when (code) {
        SmsManager.RESULT_ERROR_GENERIC_FAILURE -> "RESULT_ERROR_GENERIC_FAILURE"
        SmsManager.RESULT_ERROR_RADIO_OFF -> "RESULT_ERROR_RADIO_OFF"
        SmsManager.RESULT_ERROR_NULL_PDU -> "RESULT_ERROR_NULL_PDU"
        SmsManager.RESULT_ERROR_NO_SERVICE -> "RESULT_ERROR_NO_SERVICE"
        SmsManager.RESULT_ERROR_LIMIT_EXCEEDED -> "RESULT_ERROR_LIMIT_EXCEEDED"
        SmsManager.RESULT_ERROR_SHORT_CODE_NOT_ALLOWED -> "RESULT_ERROR_SHORT_CODE_NOT_ALLOWED"
        SmsManager.RESULT_ERROR_SHORT_CODE_NEVER_ALLOWED -> "RESULT_ERROR_SHORT_CODE_NEVER_ALLOWED"
        else -> "UNKNOWN_SMS_ERROR"
    }

    private fun mmsErrorName(code: Int): String = when (code) {
        SmsManager.MMS_ERROR_UNSPECIFIED -> "MMS_ERROR_UNSPECIFIED"
        SmsManager.MMS_ERROR_INVALID_APN -> "MMS_ERROR_INVALID_APN"
        SmsManager.MMS_ERROR_UNABLE_CONNECT_MMS -> "MMS_ERROR_UNABLE_CONNECT_MMS"
        SmsManager.MMS_ERROR_HTTP_FAILURE -> "MMS_ERROR_HTTP_FAILURE"
        SmsManager.MMS_ERROR_IO_ERROR -> "MMS_ERROR_IO_ERROR"
        SmsManager.MMS_ERROR_RETRY -> "MMS_ERROR_RETRY"
        SmsManager.MMS_ERROR_CONFIGURATION_ERROR -> "MMS_ERROR_CONFIGURATION_ERROR"
        SmsManager.MMS_ERROR_NO_DATA_NETWORK -> "MMS_ERROR_NO_DATA_NETWORK"
        else -> "UNKNOWN_MMS_ERROR"
    }

    companion object {
        const val ACTION_MMS_SENT = "kr.pe.ssun.textflow.text_flow.ACTION_MMS_SENT"
        const val ACTION_SMS_SENT = "kr.pe.ssun.textflow.text_flow.ACTION_SMS_SENT"

        const val EXTRA_DESTINATION = "extra_destination"
        const val EXTRA_BODY = "extra_body"
        const val EXTRA_PDU_FILE_PATH = "extra_pdu_file_path"
        const val EXTRA_CONTENT_URI = "extra_content_uri"
        const val EXTRA_FALLBACK_ALLOWED = "extra_fallback_allowed"
        const val EXTRA_IS_FALLBACK = "extra_is_fallback"
        const val EXTRA_PART_INDEX = "extra_part_index"
        const val EXTRA_PART_COUNT = "extra_part_count"

        const val EXTRA_RECORD_ID = "extra_record_id"
        const val EXTRA_RUN_ID = "extra_run_id"
        const val EXTRA_FILTER_TITLE = "extra_filter_title"
        const val EXTRA_MESSAGE_TYPE = "extra_message_type"
        const val EXTRA_SENDER = "extra_sender"
        const val EXTRA_KEEP_HISTORY = "extra_keep_history"
        const val EXTRA_NOTIFY_RESULT = "extra_notify_result"

        private val failedRecordIds: MutableSet<String> = Collections.synchronizedSet(mutableSetOf())
        private val completedProgressRecordIds: MutableSet<String> = Collections.synchronizedSet(mutableSetOf())
        private val executor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "TextFlowSentWorker")
        }
    }
}
