package kr.pe.ssun.textflow.text_flow

import android.content.Context
import android.net.Uri
import android.os.PowerManager
import android.util.Log
import org.json.JSONObject
import java.io.BufferedOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

private const val webhookTag = "TextFlowWebhook"

/**
 * HTTP/HTTPS Webhook 및 텔레그램 Bot API 메시지 전달 담당.
 * - 텔레그램 URL 형식: https://api.telegram.org/bot<BOT_TOKEN>/sendMessage?chat_id=<CHAT_ID>
 * - Slack / Discord Webhook URL 자동 호환
 * - 그 외 일반 HTTP(S) URL에는 JSON 페이로드로 POST 전송
 */
object WebhookSender {
    private const val CONNECT_TIMEOUT_MS = 10_000
    private const val READ_TIMEOUT_MS = 10_000
    private const val WAKE_LOCK_TIMEOUT_MS = 25_000L
    private const val TELEGRAM_MAX_TEXT_LENGTH = 4000
    private const val RETRY_DELAY_MS = 1500L

    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "TextFlowWebhookWorker")
    }

    fun isHttpUrl(rawDestination: String): Boolean {
        val trimmed = rawDestination.trim()
        if (!trimmed.startsWith("http://", ignoreCase = true) &&
            !trimmed.startsWith("https://", ignoreCase = true)
        ) {
            return false
        }
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return false
        return !uri.host.isNullOrBlank()
    }

    fun isTelegramSendMessageUrl(url: String): Boolean {
        val uri = runCatching { Uri.parse(url.trim()) }.getOrNull() ?: return false
        val host = uri.host?.lowercase().orEmpty()
        val path = uri.path?.lowercase().orEmpty()
        return host == "api.telegram.org" && path.contains("/sendmessage")
    }

    /**
     * 텔레그램 봇 토큰이 로그/이력/알림에 평문 노출되지 않도록 마스킹한 표시용 대상을 반환합니다.
     */
    fun displayDestination(url: String): String {
        val trimmed = url.trim()
        val uri = runCatching { Uri.parse(trimmed) }.getOrNull() ?: return trimmed
        if (isTelegramSendMessageUrl(trimmed)) {
            val chatId = uri.getQueryParameter("chat_id")?.trim().orEmpty()
            return if (chatId.isNotEmpty()) "Telegram ($chatId)" else "Telegram"
        }
        val host = uri.host.orEmpty()
        return if (host.isNotEmpty()) host else trimmed
    }

    fun send(
        context: Context,
        rawUrl: String,
        body: String,
        receivedAt: Long,
        metadata: ForwardingMetadata?,
    ) {
        val appContext = context.applicationContext
        val cleanUrl = rawUrl.trim()
        val isTelegram = isTelegramSendMessageUrl(cleanUrl)
        val transport = if (isTelegram) {
            ForwardingHistoryStorage.TRANSPORT_TELEGRAM
        } else {
            ForwardingHistoryStorage.TRANSPORT_WEBHOOK
        }
        val safeDestination = displayDestination(cleanUrl)

        if (metadata?.keepHistory == true) {
            ForwardingHistoryStorage.recordPending(
                context = appContext,
                id = metadata.recordId,
                filterTitle = metadata.filterTitle,
                messageType = metadata.messageType,
                sender = metadata.sender,
                destination = safeDestination,
                body = body,
                transport = transport,
            )
        }

        val wakeLock = acquireShortWakeLock(appContext)
        executor.execute {
            try {
                val result = executeWithRetry {
                    if (isTelegram) {
                        sendTelegramMessage(cleanUrl, body)
                    } else {
                        sendGenericWebhook(cleanUrl, body, receivedAt, metadata)
                    }
                }

                if (result.success) {
                    Log.i(webhookTag, "URL 전달 성공 ($safeDestination, transport=$transport)")
                    if (metadata?.keepHistory == true) {
                        ForwardingHistoryStorage.updateStatus(
                            context = appContext,
                            id = metadata.recordId,
                            status = ForwardingHistoryStorage.STATUS_SENT,
                            transport = transport,
                        )
                    }
                    if (metadata?.notifyResult == true) {
                        ForwardingResultNotifier.notifyResult(
                            context = appContext,
                            filterTitle = metadata.filterTitle,
                            sender = metadata.sender,
                            destination = safeDestination,
                            status = ForwardingHistoryStorage.STATUS_SENT,
                            transport = transport,
                        )
                    }
                    ForwardingRunTracker.markTargetFinished(metadata?.runId, success = true)
                } else {
                    val reason = result.errorDetail ?: "알 수 없는 HTTP 오류"
                    Log.e(webhookTag, "URL 전달 실패 ($safeDestination): $reason")
                    if (metadata?.keepHistory == true) {
                        ForwardingHistoryStorage.updateStatus(
                            context = appContext,
                            id = metadata.recordId,
                            status = ForwardingHistoryStorage.STATUS_FAILED,
                            transport = transport,
                            errorDetail = reason,
                        )
                    }
                    if (metadata?.notifyResult == true) {
                        ForwardingResultNotifier.notifyResult(
                            context = appContext,
                            filterTitle = metadata.filterTitle,
                            sender = metadata.sender,
                            destination = safeDestination,
                            status = ForwardingHistoryStorage.STATUS_FAILED,
                            transport = transport,
                            errorDetail = reason,
                        )
                    }
                    ForwardingRunTracker.markTargetFinished(metadata?.runId, success = false)
                }
            } catch (error: Throwable) {
                val reason = "전송 예외: ${error.message ?: error.javaClass.simpleName}"
                Log.e(webhookTag, "URL 전달 중 예기치 않은 오류 ($safeDestination)", error)
                if (metadata?.keepHistory == true) {
                    ForwardingHistoryStorage.updateStatus(
                        context = appContext,
                        id = metadata.recordId,
                        status = ForwardingHistoryStorage.STATUS_FAILED,
                        transport = transport,
                        errorDetail = reason,
                    )
                }
                if (metadata?.notifyResult == true) {
                    ForwardingResultNotifier.notifyResult(
                        context = appContext,
                        filterTitle = metadata.filterTitle,
                        sender = metadata.sender,
                        destination = safeDestination,
                        status = ForwardingHistoryStorage.STATUS_FAILED,
                        transport = transport,
                        errorDetail = reason,
                    )
                }
                ForwardingRunTracker.markTargetFinished(metadata?.runId, success = false)
            } finally {
                runCatching {
                    if (wakeLock?.isHeld == true) {
                        wakeLock.release()
                    }
                }
            }
        }
    }

    private fun executeWithRetry(block: () -> HttpDeliveryResult): HttpDeliveryResult {
        val first = block()
        if (first.success || !first.retryable) {
            return first
        }
        Log.w(webhookTag, "일시적 HTTP 오류로 재시도 예정: ${first.errorDetail}")
        runCatching { Thread.sleep(RETRY_DELAY_MS) }
        return block()
    }

    private fun sendTelegramMessage(rawUrl: String, body: String): HttpDeliveryResult {
        val uri = Uri.parse(rawUrl)
        val chatId = uri.getQueryParameter("chat_id")?.trim().orEmpty()
        if (chatId.isEmpty()) {
            return HttpDeliveryResult(
                success = false,
                retryable = false,
                errorDetail = "텔레그램 URL에 chat_id 파라미터가 없습니다. (?chat_id=... 형식으로 입력)",
            )
        }

        val endpointUrl = uri.buildUpon().clearQuery().build().toString()
        val parseMode = uri.getQueryParameter("parse_mode")?.trim()?.takeIf { it.isNotEmpty() }
        val messageThreadId = uri.getQueryParameter("message_thread_id")?.trim()?.toLongOrNull()

        val chunks = splitTelegramText(body)
        for (chunk in chunks) {
            val payload = JSONObject().apply {
                put("chat_id", chatId)
                put("text", chunk)
                if (parseMode != null) {
                    put("parse_mode", parseMode)
                }
                if (messageThreadId != null) {
                    put("message_thread_id", messageThreadId)
                }
            }

            val response = postJson(endpointUrl, payload.toString())
            if (!response.success) {
                val telegramDesc = parseTelegramErrorDescription(response.responseBody)
                val detail = if (!telegramDesc.isNullOrBlank()) {
                    "HTTP ${response.statusCode}: $telegramDesc"
                } else {
                    response.errorDetail
                }
                return response.copy(errorDetail = detail)
            }

            val okFlag = runCatching {
                JSONObject(response.responseBody.orEmpty()).optBoolean("ok", true)
            }.getOrDefault(true)
            if (!okFlag) {
                val desc = parseTelegramErrorDescription(response.responseBody) ?: "Telegram API ok=false"
                return HttpDeliveryResult(
                    success = false,
                    retryable = false,
                    statusCode = response.statusCode,
                    errorDetail = desc,
                )
            }
        }

        return HttpDeliveryResult(success = true, retryable = false, statusCode = 200)
    }

    private fun sendGenericWebhook(
        rawUrl: String,
        body: String,
        receivedAt: Long,
        metadata: ForwardingMetadata?,
    ): HttpDeliveryResult {
        val uri = Uri.parse(rawUrl)
        val host = uri.host?.lowercase().orEmpty()
        val path = uri.path?.lowercase().orEmpty()

        val payload = when {
            host == "hooks.slack.com" -> JSONObject().apply {
                put("text", body)
            }
            (host.endsWith("discord.com") || host.endsWith("discordapp.com")) &&
                path.contains("/api/webhooks/") -> JSONObject().apply {
                put("content", body.take(2000))
            }
            else -> JSONObject().apply {
                put("messageType", metadata?.messageType ?: "sms")
                put("sender", metadata?.sender ?: "알 수 없음")
                put("body", body)
                put("text", body)
                put("receivedAt", receivedAt)
                if (!metadata?.filterTitle.isNullOrBlank()) {
                    put("filterTitle", metadata?.filterTitle)
                }
            }
        }

        return postJson(rawUrl, payload.toString())
    }

    private fun postJson(endpointUrl: String, jsonBody: String): HttpDeliveryResult {
        var connection: HttpURLConnection? = null
        return try {
            val url = URL(endpointUrl)
            connection = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                setRequestProperty("Accept", "application/json")
            }

            val bytes = jsonBody.toByteArray(Charsets.UTF_8)
            connection.setFixedLengthStreamingMode(bytes.size)
            BufferedOutputStream(connection.outputStream).use { out ->
                out.write(bytes)
                out.flush()
            }

            val statusCode = connection.responseCode
            val stream = if (statusCode in 200..299) {
                connection.inputStream
            } else {
                connection.errorStream
            }
            val responseBody = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }

            if (statusCode in 200..299) {
                HttpDeliveryResult(
                    success = true,
                    retryable = false,
                    statusCode = statusCode,
                    responseBody = responseBody,
                )
            } else {
                val retryable = statusCode == 429 || statusCode >= 500
                val snippet = responseBody?.trim()?.take(160).orEmpty()
                val detail = if (snippet.isNotEmpty()) {
                    "HTTP $statusCode: $snippet"
                } else {
                    "HTTP $statusCode"
                }
                HttpDeliveryResult(
                    success = false,
                    retryable = retryable,
                    statusCode = statusCode,
                    responseBody = responseBody,
                    errorDetail = detail,
                )
            }
        } catch (error: IOException) {
            HttpDeliveryResult(
                success = false,
                retryable = true,
                errorDetail = "네트워크 오류: ${error.message ?: error.javaClass.simpleName}",
            )
        } catch (error: Throwable) {
            HttpDeliveryResult(
                success = false,
                retryable = false,
                errorDetail = "요청 오류: ${error.message ?: error.javaClass.simpleName}",
            )
        } finally {
            connection?.disconnect()
        }
    }

    private fun parseTelegramErrorDescription(responseBody: String?): String? {
        if (responseBody.isNullOrBlank()) {
            return null
        }
        return runCatching {
            JSONObject(responseBody).optString("description", "").takeIf { it.isNotBlank() }
        }.getOrNull()
    }

    private fun splitTelegramText(text: String): List<String> {
        if (text.length <= TELEGRAM_MAX_TEXT_LENGTH) {
            return listOf(text)
        }
        val chunks = mutableListOf<String>()
        var offset = 0
        while (offset < text.length) {
            val end = minOf(offset + TELEGRAM_MAX_TEXT_LENGTH, text.length)
            chunks.add(text.substring(offset, end))
            offset = end
        }
        return chunks
    }

    private fun acquireShortWakeLock(context: Context): PowerManager.WakeLock? {
        return runCatching {
            val powerManager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                ?: return null
            powerManager.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "TextFlow:WebhookWakeLock",
            ).apply {
                setReferenceCounted(false)
                acquire(WAKE_LOCK_TIMEOUT_MS)
            }
        }.getOrNull()
    }
}

private data class HttpDeliveryResult(
    val success: Boolean,
    val retryable: Boolean,
    val statusCode: Int = -1,
    val responseBody: String? = null,
    val errorDetail: String? = null,
)
