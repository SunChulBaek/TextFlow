package kr.pe.ssun.textflow.text_flow

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

data class ForwardingHistoryEntry(
    val id: String,
    val timestamp: Long,
    val filterTitle: String,
    val messageType: String,
    val sender: String,
    val destination: String,
    val bodyPreview: String,
    val transport: String,
    val status: String,
    val errorDetail: String? = null,
) {
    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("timestamp", timestamp)
        put("filterTitle", filterTitle)
        put("messageType", messageType)
        put("sender", sender)
        put("destination", destination)
        put("bodyPreview", bodyPreview)
        put("transport", transport)
        put("status", status)
        if (!errorDetail.isNullOrBlank()) {
            put("errorDetail", errorDetail)
        }
    }

    fun toChannelMap(): Map<String, Any?> = mapOf(
        "id" to id,
        "timestamp" to timestamp,
        "filterTitle" to filterTitle,
        "messageType" to messageType,
        "sender" to sender,
        "destination" to destination,
        "bodyPreview" to bodyPreview,
        "transport" to transport,
        "status" to status,
        "errorDetail" to errorDetail,
    )

    companion object {
        fun fromJson(json: JSONObject): ForwardingHistoryEntry = ForwardingHistoryEntry(
            id = json.optString("id", UUID.randomUUID().toString()),
            timestamp = json.optLong("timestamp", 0L),
            filterTitle = json.optString("filterTitle", ""),
            messageType = json.optString("messageType", "sms"),
            sender = json.optString("sender", "알 수 없음"),
            destination = json.optString("destination", ""),
            bodyPreview = json.optString("bodyPreview", ""),
            transport = json.optString("transport", "sms"),
            status = json.optString("status", ForwardingHistoryStorage.STATUS_PENDING),
            errorDetail = json.optString("errorDetail", "").takeIf { it.isNotBlank() },
        )
    }
}

/**
 * 메시지 전달 이력 및 실패 사유를 로컬 SharedPreferences(JSON)에 영속 저장합니다.
 * 발송 요청 시 pending 레코드를 기록하고, sentIntent 수신 시 동일 id 레코드의 최종 상태와
 * 오류 사유를 갱신합니다.
 */
object ForwardingHistoryStorage {
    const val STATUS_PENDING = "pending"
    const val STATUS_SENT = "sent"
    const val STATUS_FALLBACK_SENT = "fallback_sent"
    const val STATUS_FAILED = "failed"

    const val TRANSPORT_SMS = "sms"
    const val TRANSPORT_MMS = "mms"
    const val TRANSPORT_MULTIPART_SMS_FALLBACK = "multipart_sms_fallback"
    const val TRANSPORT_TELEGRAM = "telegram"
    const val TRANSPORT_WEBHOOK = "webhook"

    private const val PREFS_NAME = "textflow_forwarding_history_store"
    private const val KEY_HISTORY_JSON = "history_json"
    private const val MAX_ENTRIES = 200
    private const val MAX_BODY_PREVIEW_LENGTH = 300

    private val lock = Any()

    fun recordPending(
        context: Context,
        id: String,
        filterTitle: String,
        messageType: String,
        sender: String,
        destination: String,
        body: String,
        transport: String,
    ) {
        val entry = ForwardingHistoryEntry(
            id = id,
            timestamp = System.currentTimeMillis(),
            filterTitle = filterTitle,
            messageType = messageType,
            sender = sender.ifBlank { "알 수 없음" },
            destination = destination,
            bodyPreview = trimPreview(body),
            transport = transport,
            status = STATUS_PENDING,
            errorDetail = null,
        )

        synchronized(lock) {
            val entries = loadInternal(context.applicationContext)
            entries.add(0, entry)
            while (entries.size > MAX_ENTRIES) {
                entries.removeAt(entries.lastIndex)
            }
            saveInternal(context.applicationContext, entries)
        }
    }

    fun updateStatus(
        context: Context,
        id: String,
        status: String,
        transport: String? = null,
        errorDetail: String? = null,
        preserveFailure: Boolean = false,
    ) {
        if (id.isBlank()) {
            return
        }

        synchronized(lock) {
            val appContext = context.applicationContext
            val entries = loadInternal(appContext)
            val index = entries.indexOfFirst { it.id == id }
            if (index < 0) {
                return
            }

            val current = entries[index]
            // 멀티파트 SMS 중 앞 파트가 이미 실패했다면 뒤 파트 성공으로 실패 상태를 덮어쓰지 않습니다.
            if (preserveFailure && current.status == STATUS_FAILED) {
                return
            }

            entries[index] = current.copy(
                status = status,
                transport = transport ?: current.transport,
                errorDetail = errorDetail ?: if (status == STATUS_SENT || status == STATUS_FALLBACK_SENT) {
                    current.errorDetail
                } else {
                    errorDetail
                },
            )
            saveInternal(appContext, entries)
        }
    }

    fun loadAll(context: Context): List<ForwardingHistoryEntry> {
        synchronized(lock) {
            return loadInternal(context.applicationContext)
        }
    }

    fun clear(context: Context) {
        synchronized(lock) {
            context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .remove(KEY_HISTORY_JSON)
                .apply()
        }
    }

    private fun loadInternal(context: Context): MutableList<ForwardingHistoryEntry> {
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_HISTORY_JSON, null)
            ?: return mutableListOf()

        val array = runCatching { JSONArray(raw) }.getOrNull() ?: return mutableListOf()
        val result = mutableListOf<ForwardingHistoryEntry>()
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index) ?: continue
            result.add(ForwardingHistoryEntry.fromJson(item))
        }
        return result
    }

    private fun saveInternal(context: Context, entries: List<ForwardingHistoryEntry>) {
        val array = JSONArray()
        entries.forEach { array.put(it.toJson()) }
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_HISTORY_JSON, array.toString())
            .apply()
    }

    private fun trimPreview(body: String): String {
        val clean = body.trim()
        if (clean.length <= MAX_BODY_PREVIEW_LENGTH) {
            return clean
        }
        return "${clean.take(MAX_BODY_PREVIEW_LENGTH)}…"
    }
}
