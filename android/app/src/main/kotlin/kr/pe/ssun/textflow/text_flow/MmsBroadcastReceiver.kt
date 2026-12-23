package kr.pe.ssun.textflow.text_flow

import android.content.BroadcastReceiver
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import android.provider.Telephony
import android.util.Log
import java.nio.charset.Charset
import java.util.concurrent.Executors

private const val mmsTag = "TextFlowMmsReceiver"

class MmsBroadcastReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val appContext = context?.applicationContext ?: return
        val action = intent?.action ?: return
        val mimeType = intent.type

        val isMmsPush = action == Telephony.Sms.Intents.WAP_PUSH_RECEIVED_ACTION ||
            action == Telephony.Sms.Intents.WAP_PUSH_DELIVER_ACTION
        val isMmsMime = mimeType == null || mimeType.equals(MMS_MIME_TYPE, ignoreCase = true)
        if (!isMmsPush || !isMmsMime) {
            return
        }

        // WAP_PUSH 수신 시점에는 MMSC에서 실제 본문(M-Retrieve.conf)을 아직 내려받기 전일 수 있습니다.
        // goAsync() 허용 시간(10초) 내에서 백그라운드 스레드로 단계적 재시도 폴링을 수행합니다.
        val triggerTimeMs = System.currentTimeMillis()
        val pendingResult = goAsync()
        val wakeLock = acquireShortWakeLock(appContext)

        pollingExecutor.execute {
            try {
                for ((attempt, delayMs) in POLL_DELAYS_MS.withIndex()) {
                    Thread.sleep(delayMs)
                    val processed = MmsInboxProcessor.processNewMmsMessages(appContext, triggerTimeMs)
                    if (processed > 0) {
                        Log.i(mmsTag, "MMS 처리 완료 (attempt=${attempt + 1}, count=$processed)")
                        return@execute
                    }
                }
                Log.w(
                    mmsTag,
                    "MMS 다운로드가 9초 내 완료되지 않음. 백그라운드 감지 서비스(ContentObserver) 활성 시 완료 즉시 이어서 처리됩니다.",
                )
            } catch (error: InterruptedException) {
                Thread.currentThread().interrupt()
            } catch (error: Throwable) {
                Log.e(mmsTag, "MMS 수신 처리 중 오류", error)
            } finally {
                runCatching { pendingResult.finish() }
                runCatching {
                    if (wakeLock?.isHeld == true) {
                        wakeLock.release()
                    }
                }
            }
        }
    }

    private fun acquireShortWakeLock(context: Context): PowerManager.WakeLock? {
        return runCatching {
            val powerManager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                ?: return null
            powerManager.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "TextFlow:MmsReceiveWakeLock",
            ).apply {
                setReferenceCounted(false)
                acquire(WAKE_LOCK_TIMEOUT_MS)
            }
        }.getOrNull()
    }

    companion object {
        private const val MMS_MIME_TYPE = "application/vnd.wap.mms-message"
        private const val WAKE_LOCK_TIMEOUT_MS = 10_000L
        // 총 9초 (goAsync 10초 ANR 제한 내에서 안전하게 재시도)
        private val POLL_DELAYS_MS = longArrayOf(1000L, 2000L, 3000L, 3000L)
        private val pollingExecutor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "TextFlowMmsPoller")
        }
    }
}

/**
 * content://mms/inbox 에서 다운로드 완료된 수신 MMS(m_type=132, M-Retrieve.conf)를
 * _id 워터마크 기반으로 안전하게 파싱/중복제거/포워딩합니다.
 * MmsBroadcastReceiver와 SmsMonitorService(ContentObserver)가 공유합니다.
 */
object MmsInboxProcessor {
    private const val MMS_RECEIVER_PREFS = "textflow_mms_receiver_store"
    private const val KEY_LAST_PROCESSED_MMS_ID = "last_processed_mms_id"
    private const val KEY_LEGACY_LAST_MMS_ID = "last_mms_id"

    // OMA MMS PduHeaders.MESSAGE_TYPE_RETRIEVE_CONF = 132 (0x84)
    private const val MESSAGE_TYPE_RETRIEVE_CONF = 132
    private const val INCOMPLETE_PART_GRACE_MS = 30_000L
    private const val INITIAL_LOOKBACK_SEC = 120L

    private val lock = Any()

    /**
     * 최초 실행 시 기존에 기기에 저장되어 있던 오래된 MMS가 한꺼번에 포워딩되지 않도록
     * 현재 inbox의 최대 _id를 워터마크로 초기화합니다.
     */
    fun seedWatermarkIfNeeded(context: Context) {
        synchronized(lock) {
            val appContext = context.applicationContext
            if (getLastProcessedId(appContext) >= 0L) {
                return
            }

            val latestId = runCatching { queryMaxInboxMmsId(appContext) }
                .onFailure { Log.w(mmsTag, "MMS 워터마크 초기화 실패 (권한 미허용 등)", it) }
                .getOrNull()
                ?: return

            saveLastProcessedId(appContext, latestId)
            Log.i(mmsTag, "MMS 워터마크 초기화 완료: lastId=$latestId")
        }
    }

    fun processNewMmsMessages(
        context: Context,
        triggerTimeMs: Long = System.currentTimeMillis(),
    ): Int {
        synchronized(lock) {
            val appContext = context.applicationContext
            var lastId = getLastProcessedId(appContext)

            // 워터마크가 없는 상태에서 브로드캐스트가 먼저 도착했다면 최근 2분 이내 수신분만 대상으로 합니다.
            val candidates = runCatching {
                if (lastId < 0L) {
                    queryRecentRetrievedMms(appContext, triggerTimeMs)
                } else {
                    queryRetrievedMmsAfter(appContext, lastId)
                }
            }.onFailure { error ->
                Log.e(mmsTag, "MMS inbox 조회 실패", error)
            }.getOrNull() ?: return 0

            if (candidates.isEmpty()) {
                if (lastId < 0L) {
                    runCatching { queryMaxInboxMmsId(appContext) }
                        .getOrNull()
                        ?.let { saveLastProcessedId(appContext, it) }
                }
                return 0
            }

            var processedCount = 0
            var highestProcessedId = lastId

            for (row in candidates) {
                val address = runCatching { queryMmsAddress(appContext, row.id) }
                    .onFailure { Log.w(mmsTag, "MMS 발신번호 조회 실패 (id=${row.id})", it) }
                    .getOrDefault("알 수 없음")

                val bodyInfo = runCatching { queryMmsBodyInfo(appContext, row.id) }
                    .onFailure { Log.w(mmsTag, "MMS 본문 조회 실패 (id=${row.id})", it) }
                    .getOrDefault(MmsBodyInfo(text = "", hasAnyPart = false))

                val subject = decodeMmsSubject(row.rawSubject, row.subjectCharset)

                // 다운로드 직후 part 테이블이 아직 쓰이는 중일 수 있으므로 30초 유예 기간 동안은
                // 워터마크를 올리지 않고 다음 폴링/ContentObserver에서 재시도합니다.
                val ageMs = System.currentTimeMillis() - row.receivedAt
                if (bodyInfo.text.isBlank() && !bodyInfo.hasAnyPart && subject.isBlank() && ageMs < INCOMPLETE_PART_GRACE_MS) {
                    Log.d(mmsTag, "MMS id=${row.id} 파트가 아직 미완성 상태 (age=${ageMs}ms) → 다음 주기에 재시도")
                    break
                }

                val finalBody = composeMmsBody(subject, bodyInfo.text)
                val event = mapOf(
                    "messageType" to "mms",
                    "address" to address,
                    "body" to finalBody,
                    "receivedAt" to row.receivedAt,
                )

                // 중복 발송을 방지하기 위해 워터마크를 먼저 기록합니다.
                highestProcessedId = maxOf(highestProcessedId, row.idLong)
                saveLastProcessedId(appContext, highestProcessedId)

                SmsStorage.save(appContext, event)
                SmsForwardingEngine.forwardIfMatched(appContext, event)
                SmsEventBridge.dispatch(event)
                processedCount += 1
            }

            // 최초 실행 시점이었다면 현재 DB의 최대 ID로 워터마크를 맞춰 오래된 건이 재조회되지 않게 합니다.
            if (lastId < 0L && highestProcessedId < 0L) {
                runCatching { queryMaxInboxMmsId(appContext) }
                    .getOrNull()
                    ?.let { saveLastProcessedId(appContext, it) }
            }

            return processedCount
        }
    }

    private fun getLastProcessedId(context: Context): Long {
        val prefs = context.getSharedPreferences(MMS_RECEIVER_PREFS, Context.MODE_PRIVATE)
        if (prefs.contains(KEY_LAST_PROCESSED_MMS_ID)) {
            return prefs.getLong(KEY_LAST_PROCESSED_MMS_ID, -1L)
        }
        // 구버전 last_mms_id 키가 있으면 마이그레이션합니다.
        val legacy = prefs.getString(KEY_LEGACY_LAST_MMS_ID, null)?.toLongOrNull()
        if (legacy != null) {
            saveLastProcessedId(context, legacy)
            return legacy
        }
        return -1L
    }

    private fun saveLastProcessedId(context: Context, id: Long) {
        context.getSharedPreferences(MMS_RECEIVER_PREFS, Context.MODE_PRIVATE)
            .edit()
            .putLong(KEY_LAST_PROCESSED_MMS_ID, id)
            .apply()
    }

    private fun queryMaxInboxMmsId(context: Context): Long {
        val inboxUri = Uri.parse("content://mms/inbox")
        val projection = arrayOf("_id")
        val selection = "m_type=?"
        val selectionArgs = arrayOf(MESSAGE_TYPE_RETRIEVE_CONF.toString())

        context.contentResolver.query(
            inboxUri,
            projection,
            selection,
            selectionArgs,
            "_id DESC",
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                return cursor.getLong(cursor.getColumnIndexOrThrow("_id"))
            }
        }
        return 0L
    }

    private fun queryRetrievedMmsAfter(context: Context, lastId: Long): List<MmsInboxRow> {
        val inboxUri = Uri.parse("content://mms/inbox")
        val projection = arrayOf("_id", "date", "sub", "sub_cs")
        val selection = "m_type=? AND _id>?"
        val selectionArgs = arrayOf(MESSAGE_TYPE_RETRIEVE_CONF.toString(), lastId.toString())
        return queryInboxRows(context, inboxUri, projection, selection, selectionArgs)
    }

    private fun queryRecentRetrievedMms(context: Context, triggerTimeMs: Long): List<MmsInboxRow> {
        val inboxUri = Uri.parse("content://mms/inbox")
        val projection = arrayOf("_id", "date", "sub", "sub_cs")
        val minDateSec = (triggerTimeMs / 1000L) - INITIAL_LOOKBACK_SEC
        val selection = "m_type=? AND date>=?"
        val selectionArgs = arrayOf(MESSAGE_TYPE_RETRIEVE_CONF.toString(), minDateSec.toString())
        return queryInboxRows(context, inboxUri, projection, selection, selectionArgs)
    }

    private fun queryInboxRows(
        context: Context,
        uri: Uri,
        projection: Array<String>,
        selection: String,
        selectionArgs: Array<String>,
    ): List<MmsInboxRow> {
        val rows = mutableListOf<MmsInboxRow>()
        context.contentResolver.query(
            uri,
            projection,
            selection,
            selectionArgs,
            "_id ASC",
        )?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow("_id")
            val dateCol = cursor.getColumnIndexOrThrow("date")
            val subCol = cursor.getColumnIndex("sub")
            val subCsCol = cursor.getColumnIndex("sub_cs")

            while (cursor.moveToNext()) {
                val idLong = cursor.getLong(idCol)
                val timestampSeconds = cursor.getLong(dateCol)
                val receivedAt = if (timestampSeconds > 0L) {
                    timestampSeconds * 1000L
                } else {
                    System.currentTimeMillis()
                }
                val rawSub = if (subCol >= 0 && !cursor.isNull(subCol)) cursor.getString(subCol) else null
                val subCs = if (subCsCol >= 0 && !cursor.isNull(subCsCol)) cursor.getInt(subCsCol) else -1

                rows.add(
                    MmsInboxRow(
                        idLong = idLong,
                        id = idLong.toString(),
                        receivedAt = receivedAt,
                        rawSubject = rawSub,
                        subjectCharset = subCs,
                    )
                )
            }
        }
        return rows
    }

    private fun queryMmsAddress(context: Context, messageId: String): String {
        val uri = Uri.parse("content://mms/$messageId/addr")
        val projection = arrayOf("address", "type")
        val selection = "type=137"

        context.contentResolver.query(uri, projection, selection, null, null)?.use { cursor ->
            val addrCol = cursor.getColumnIndexOrThrow("address")
            while (cursor.moveToNext()) {
                val address = cursor.getString(addrCol) ?: continue
                if (address.isNotBlank() && address != "insert-address-token") {
                    return address
                }
            }
        }
        return "알 수 없음"
    }

    private fun queryMmsBodyInfo(context: Context, messageId: String): MmsBodyInfo {
        val uri = Uri.parse("content://mms/part")
        val projection = arrayOf("_id", "ct", "text", "chset")
        val selection = "mid=?"
        val selectionArgs = arrayOf(messageId)

        val plainTextParts = mutableListOf<String>()
        val otherTextParts = mutableListOf<String>()
        var hasAnyPart = false

        context.contentResolver.query(uri, projection, selection, selectionArgs, "_id ASC")?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow("_id")
            val ctCol = cursor.getColumnIndexOrThrow("ct")
            val textCol = cursor.getColumnIndexOrThrow("text")
            val chsetCol = cursor.getColumnIndex("chset")

            while (cursor.moveToNext()) {
                val contentType = cursor.getString(ctCol) ?: continue
                if (!contentType.equals("application/smil", ignoreCase = true)) {
                    hasAnyPart = true
                }

                val isPlain = contentType.equals("text/plain", ignoreCase = true)
                val isOtherText = !isPlain && contentType.startsWith("text/", ignoreCase = true)
                if (!isPlain && !isOtherText) {
                    continue
                }

                val charsetMib = if (chsetCol >= 0 && !cursor.isNull(chsetCol)) {
                    cursor.getInt(chsetCol)
                } else {
                    -1
                }

                val extracted = extractPartText(
                    context = context,
                    partId = cursor.getString(idCol),
                    directText = cursor.getString(textCol),
                    charsetMib = charsetMib,
                )
                if (extracted.isNotBlank()) {
                    if (isPlain) {
                        plainTextParts.add(extracted)
                    } else {
                        otherTextParts.add(extracted)
                    }
                }
            }
        }

        val chosen = if (plainTextParts.isNotEmpty()) plainTextParts else otherTextParts
        return MmsBodyInfo(
            text = chosen.joinToString(separator = "\n"),
            hasAnyPart = hasAnyPart,
        )
    }

    private fun extractPartText(
        context: Context,
        partId: String?,
        directText: String?,
        charsetMib: Int,
    ): String {
        if (!directText.isNullOrBlank()) {
            return directText
        }
        val partIdLong = partId?.toLongOrNull() ?: return ""
        val partUri = ContentUris.withAppendedId(Uri.parse("content://mms/part"), partIdLong)
        val rawBytes = context.contentResolver.openInputStream(partUri)?.use { it.readBytes() }
            ?: return ""
        if (rawBytes.isEmpty()) {
            return ""
        }
        return decodeBytesWithCharset(rawBytes, charsetMib)
    }

    private fun decodeBytesWithCharset(bytes: ByteArray, charsetMib: Int): String {
        val explicitCharset = mibEnumToCharset(charsetMib)
        if (explicitCharset != null) {
            return String(bytes, explicitCharset)
        }

        val utf8 = String(bytes, Charsets.UTF_8)
        // UTF-8 디코딩 시 깨짐 문자(\uFFFD)가 발생하면 국내 통신사 EUC-KR/CP949로 재시도합니다.
        if (utf8.contains('\uFFFD')) {
            val koreanCharset = runCatching { Charset.forName("CP949") }
                .getOrElse { runCatching { Charset.forName("EUC-KR") }.getOrNull() }
            if (koreanCharset != null) {
                val decoded = String(bytes, koreanCharset)
                if (!decoded.contains('\uFFFD')) {
                    return decoded
                }
            }
        }
        return utf8
    }

    private fun decodeMmsSubject(rawSubject: String?, charsetMib: Int): String {
        val raw = rawSubject?.trim().orEmpty()
        if (raw.isEmpty()) {
            return ""
        }

        // AOSP TelephonyProvider는 sub 컬럼을 ISO-8859-1 바이트 문자열로 저장하는 경우가 많습니다.
        // 이미 한글 등 비-라틴 유니코드가 포함되어 있다면 그대로 사용하고, 아니면 지정 문자셋으로 재디코딩합니다.
        val hasNonLatin1 = raw.any { it.code > 0xFF }
        val decoded = if (hasNonLatin1) {
            raw
        } else {
            val rawBytes = raw.toByteArray(Charsets.ISO_8859_1)
            decodeBytesWithCharset(rawBytes, charsetMib).trim()
        }

        // 통신사/단말 기본 플레이스홀더 제목은 본문에 불필요하게 붙지 않도록 제외합니다.
        val lowered = decoded.lowercase().replace(" ", "")
        if (lowered == "제목없음" || lowered == "nosubject" || lowered == "(nosubject)") {
            return ""
        }
        return decoded
    }

    private fun composeMmsBody(subject: String, bodyText: String): String {
        val cleanSubject = subject.trim()
        val cleanBody = bodyText.trim()
        return when {
            cleanSubject.isNotEmpty() && cleanBody.isNotEmpty() -> {
                if (cleanBody.contains(cleanSubject)) cleanBody else "[$cleanSubject]\n$cleanBody"
            }
            cleanBody.isNotEmpty() -> cleanBody
            cleanSubject.isNotEmpty() -> cleanSubject
            else -> "(MMS 본문 없음 또는 첨부 전용)"
        }
    }

    private fun mibEnumToCharset(mibEnum: Int): Charset? {
        val name = when (mibEnum) {
            3 -> "US-ASCII"
            4 -> "ISO-8859-1"
            38 -> "EUC-KR"
            106 -> "UTF-8"
            1000, 1015 -> "UTF-16"
            else -> return null
        }
        return runCatching { Charset.forName(name) }.getOrNull()
    }
}

private data class MmsInboxRow(
    val idLong: Long,
    val id: String,
    val receivedAt: Long,
    val rawSubject: String?,
    val subjectCharset: Int,
)

private data class MmsBodyInfo(
    val text: String,
    val hasAnyPart: Boolean,
)
