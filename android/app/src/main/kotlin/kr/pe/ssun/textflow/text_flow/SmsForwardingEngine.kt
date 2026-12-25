package kr.pe.ssun.textflow.text_flow

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

private const val filterStoreName = "textflow_filter_store"
private const val keyFiltersJson = "filters_json"
private const val forwardingTag = "TextFlowForwarding"

data class ForwardingFilterConfig(
	val id: Int = 0,
	val title: String,
	val enabled: Boolean,
	val allowSms: Boolean,
	val allowMms: Boolean,
	val allowNotification: Boolean = false,
	val appPackages: List<String> = emptyList(),
	val forwardAll: Boolean,
	val ignoreCase: Boolean,
	val useWildcard: Boolean,
	val senderConditions: List<String>,
	val messageConditions: List<String>,
	val destinations: List<String>,
	val keepHistory: Boolean = true,
	val notifyResult: Boolean = true,
)

data class ForwardingMetadata(
	val recordId: String,
	val runId: String = "",
	val filterTitle: String,
	val messageType: String,
	val sender: String,
	val keepHistory: Boolean,
	val notifyResult: Boolean,
)

object FilterConfigStorage {
	fun saveFilters(context: Context, filters: List<*>) {
		val jsonArray = JSONArray()
		filters.forEach { raw ->
			if (raw !is Map<*, *>) {
				return@forEach
			}

			val json = JSONObject().apply {
				val rawId = when (val value = raw["id"]) {
					is Int -> value
					is Number -> value.toInt()
					else -> 0
				}
				put("id", rawId)
				put("title", raw["title"] as? String ?: "")
				put("enabled", raw["enabled"] as? Boolean ?: true)
				put("allowSms", raw["allowSms"] as? Boolean ?: true)
				put("allowMms", raw["allowMms"] as? Boolean ?: true)
				put("allowNotification", raw["allowNotification"] as? Boolean ?: false)
				put("appPackages", JSONArray((raw["appPackages"] as? List<*>) ?: emptyList<Any?>()))
				put("forwardAll", raw["forwardAll"] as? Boolean ?: true)
				put("ignoreCase", raw["ignoreCase"] as? Boolean ?: true)
				put("useWildcard", raw["useWildcard"] as? Boolean ?: false)
				put("senderConditions", JSONArray((raw["senderConditions"] as? List<*>) ?: emptyList<Any?>()))
				put("messageConditions", JSONArray((raw["messageConditions"] as? List<*>) ?: emptyList<Any?>()))
				put("destinations", JSONArray((raw["destinations"] as? List<*>) ?: emptyList<Any?>()))
				put("keepHistory", raw["keepHistory"] as? Boolean ?: true)
				put("notifyResult", raw["notifyResult"] as? Boolean ?: true)
			}

			jsonArray.put(json)
		}

		context.getSharedPreferences(filterStoreName, Context.MODE_PRIVATE)
			.edit()
			.putString(keyFiltersJson, jsonArray.toString())
			.apply()
	}

	fun loadFilters(context: Context): List<ForwardingFilterConfig> {
		val rawJson = context.getSharedPreferences(filterStoreName, Context.MODE_PRIVATE)
			.getString(keyFiltersJson, null)
			?: return emptyList()

		val jsonArray = runCatching { JSONArray(rawJson) }.getOrNull() ?: return emptyList()
		val filters = mutableListOf<ForwardingFilterConfig>()

		for (index in 0 until jsonArray.length()) {
			val item = jsonArray.optJSONObject(index) ?: continue
			filters.add(
				ForwardingFilterConfig(
					id = item.optInt("id", index + 1),
					title = item.optString("title", ""),
					enabled = item.optBoolean("enabled", true),
					allowSms = item.optBoolean("allowSms", true),
					allowMms = item.optBoolean("allowMms", true),
					allowNotification = item.optBoolean("allowNotification", false),
					appPackages = item.optStringList("appPackages"),
					forwardAll = item.optBoolean("forwardAll", true),
					ignoreCase = item.optBoolean("ignoreCase", true),
					useWildcard = item.optBoolean("useWildcard", false),
					senderConditions = item.optStringList("senderConditions"),
					messageConditions = item.optStringList("messageConditions"),
					destinations = item.optStringList("destinations"),
					keepHistory = item.optBoolean("keepHistory", true),
					notifyResult = item.optBoolean("notifyResult", true),
				)
			)
		}

		return filters
	}
}

/**
 * 자기 번호를 포워딩 대상으로 잘못 설정했을 때 발생하는 무한 재전달 루프를 차단합니다.
 * 최근 15초 내에 앱이 전송한 (정규화 대상번호, 본문)과 동일한 발신자/본문 조합이 되돌아오면
 * 자기 발신 루프로 간주해 전달을 건너뜁니다.
 */
private object ForwardingLoopGuard {
	private const val LOOP_WINDOW_MS = 15_000L
	private val lock = Any()
	private val recentDispatches = mutableListOf<DispatchedFingerprint>()

	private data class DispatchedFingerprint(
		val normalizedDestination: String,
		val normalizedBody: String,
		val dispatchedAtMs: Long,
	)

	fun recordOutgoing(normalizedDestination: String, body: String) {
		val now = System.currentTimeMillis()
		val cleanBody = body.trim()
		synchronized(lock) {
			pruneExpiredLocked(now)
			recentDispatches.add(
				DispatchedFingerprint(
					normalizedDestination = normalizedDestination,
					normalizedBody = cleanBody,
					dispatchedAtMs = now,
				)
			)
		}
	}

	fun isLikelySelfLoop(normalizedSender: String, body: String): Boolean {
		if (normalizedSender.isBlank()) {
			return false
		}
		val now = System.currentTimeMillis()
		val cleanBody = body.trim()
		synchronized(lock) {
			pruneExpiredLocked(now)
			return recentDispatches.any { entry ->
				entry.normalizedDestination == normalizedSender &&
					entry.normalizedBody == cleanBody
			}
		}
	}

	private fun pruneExpiredLocked(nowMs: Long) {
		val cutoff = nowMs - LOOP_WINDOW_MS
		recentDispatches.removeAll { it.dispatchedAtMs < cutoff }
	}
}

object SmsForwardingEngine {
	fun hasEnabledNotificationFilterForPackage(context: Context, packageName: String): Boolean {
		val cleanPkg = packageName.trim()
		if (cleanPkg.isEmpty()) {
			return false
		}
		return FilterConfigStorage.loadFilters(context).any { filter ->
			filter.enabled &&
				filter.allowNotification &&
				filter.appPackages.any { it.equals(cleanPkg, ignoreCase = true) }
		}
	}

	fun forwardIfMatched(context: Context, event: Map<String, Any?>) {
		val messageType = (event["messageType"] as? String)?.lowercase() ?: "sms"
		val address = (event["address"] as? String).orEmpty()
		val packageName = (event["packageName"] as? String)?.trim().orEmpty()
		val notifTitle = (event["title"] as? String)?.trim().orEmpty()
		val body = (event["body"] as? String).orEmpty()
		val receivedAt = when (val raw = event["receivedAt"]) {
			is Long -> raw
			is Number -> raw.toLong()
			is String -> raw.toLongOrNull() ?: System.currentTimeMillis()
			else -> System.currentTimeMillis()
		}

		if (messageType != "notification") {
			val normalizedSender = normalizeAddressForMatch(address, keepWildcard = false)
			if (ForwardingLoopGuard.isLikelySelfLoop(normalizedSender, body)) {
				Log.w(
					forwardingTag,
					"자기 번호 무한 포워딩 루프 감지 → 전달 건너뜀 ($messageType from $address)",
				)
				return
			}
		}

		val filters = FilterConfigStorage.loadFilters(context)
		if (filters.isEmpty()) {
			Log.d(forwardingTag, "Skip forwarding ($messageType from $address): no filters configured")
			return
		}

		val matchedFilters = filters
			.asSequence()
			.filter { it.enabled }
			.filter { matchesType(it, messageType) }
			.filter { matchesAppPackage(it, messageType, packageName) }
			.filter { matchesConditions(it, messageType, address, notifTitle, body) }
			.toList()

		if (matchedFilters.isEmpty()) {
			Log.d(forwardingTag, "No filter matched ($messageType from $address, bodyLen=${body.length})")
			return
		}

		// 여러 필터가 동시에 매칭되어도 동일 수신 대상(번호/URL)으로 중복 발송되지 않도록 dedupe합니다.
		val sentPairs = mutableSetOf<Pair<String, String>>()

		matchedFilters.forEach { filter ->
			val urlDestinations = filter.destinations
				.asSequence()
				.map { it.trim() }
				.filter { WebhookSender.isHttpUrl(it) }
				.distinct()
				.toList()

			val phoneDestinations = filter.destinations
				.asSequence()
				.filterNot { WebhookSender.isHttpUrl(it) }
				.map { normalizePhone(it) }
				.filter { it.isNotEmpty() }
				.distinct()
				.toList()

			if (phoneDestinations.isEmpty() && urlDestinations.isEmpty()) {
				Log.w(forwardingTag, "Filter '${filter.title}' matched but has no valid phone or URL destinations")
				return@forEach
			}

			val smsForwardedText = buildSmsForwardedMessage(messageType, notifTitle, body)
			val urlForwardedText = buildUrlForwardedMessage(body)
			val targetPhones = phoneDestinations.filter { sentPairs.add(it to smsForwardedText) }
			val targetUrls = urlDestinations.filter { sentPairs.add(it to urlForwardedText) }
			val totalTargets = targetPhones.size + targetUrls.size
			if (totalTargets == 0) {
				return@forEach
			}

			val runId = ForwardingRunTracker.startRun(
				filterId = filter.id,
				filterTitle = filter.title,
				totalTargets = totalTargets,
			)

			targetPhones.forEach { destination ->
				val metadata = ForwardingMetadata(
					recordId = UUID.randomUUID().toString(),
					runId = runId,
					filterTitle = filter.title,
					messageType = messageType,
					sender = address.ifBlank { "알 수 없음" },
					keepHistory = filter.keepHistory,
					notifyResult = filter.notifyResult,
				)
				val normalizedDestination = normalizeAddressForMatch(destination, keepWildcard = false)
				if (normalizedDestination.isNotBlank()) {
					ForwardingLoopGuard.recordOutgoing(normalizedDestination, smsForwardedText)
				}
				Log.i(
					forwardingTag,
					"Forwarding $messageType via filter '${filter.title}' -> $destination (len=${smsForwardedText.length}, recordId=${metadata.recordId})",
				)
				sendSms(context, destination, smsForwardedText, metadata)
			}

			targetUrls.forEach { destinationUrl ->
				val metadata = ForwardingMetadata(
					recordId = UUID.randomUUID().toString(),
					runId = runId,
					filterTitle = filter.title,
					messageType = messageType,
					sender = address.ifBlank { "알 수 없음" },
					keepHistory = filter.keepHistory,
					notifyResult = filter.notifyResult,
				)
				Log.i(
					forwardingTag,
					"Forwarding $messageType via filter '${filter.title}' -> ${WebhookSender.displayDestination(destinationUrl)} (len=${urlForwardedText.length}, recordId=${metadata.recordId})",
				)
				WebhookSender.send(context, destinationUrl, urlForwardedText, receivedAt, metadata)
			}
		}
	}

	private fun matchesType(filter: ForwardingFilterConfig, messageType: String): Boolean {
		return when (messageType) {
			"mms" -> filter.allowMms
			"notification" -> filter.allowNotification
			else -> filter.allowSms
		}
	}

	private fun matchesAppPackage(
		filter: ForwardingFilterConfig,
		messageType: String,
		packageName: String,
	): Boolean {
		if (messageType != "notification") {
			return true
		}
		if (packageName.isBlank() || filter.appPackages.isEmpty()) {
			return false
		}
		return filter.appPackages.any { it.equals(packageName, ignoreCase = true) }
	}

	private fun matchesConditions(
		filter: ForwardingFilterConfig,
		messageType: String,
		address: String,
		notifTitle: String,
		body: String,
	): Boolean {
		if (filter.forwardAll) {
			return true
		}

		val senderMatched = if (messageType == "notification") {
			val targetTitle = notifTitle.ifBlank { address }
			filter.senderConditions.any { condition ->
				matchesCondition(targetTitle, condition, filter.ignoreCase, filter.useWildcard) ||
					(targetTitle != address &&
						matchesCondition(address, condition, filter.ignoreCase, filter.useWildcard))
			}
		} else {
			filter.senderConditions.any { condition ->
				matchesSenderCondition(address, condition, filter.useWildcard)
			}
		}
		if (senderMatched) {
			return true
		}

		return filter.messageConditions.any { condition ->
			matchesCondition(body, condition, filter.ignoreCase, filter.useWildcard)
		}
	}

	private fun matchesSenderCondition(targetAddress: String, condition: String, useWildcard: Boolean): Boolean {
		val normalizedTarget = normalizeAddressForMatch(targetAddress, keepWildcard = false)
		val normalizedCondition = normalizeAddressForMatch(condition, keepWildcard = useWildcard)
		if (normalizedCondition.isBlank() || normalizedTarget.isBlank()) {
			return false
		}

		if (!useWildcard) {
			return normalizedTarget.contains(normalizedCondition)
		}

		val regexPattern = Regex.escape(normalizedCondition).replace("\\*", ".*")
		return Regex(regexPattern, RegexOption.DOT_MATCHES_ALL).containsMatchIn(normalizedTarget)
	}

	private fun matchesCondition(
		target: String,
		condition: String,
		ignoreCase: Boolean,
		useWildcard: Boolean,
	): Boolean {
		val normalizedTarget = if (ignoreCase) target.lowercase() else target
		val normalizedCondition = if (ignoreCase) condition.lowercase() else condition
		if (normalizedCondition.isBlank()) {
			return false
		}

		if (!useWildcard) {
			return normalizedTarget.contains(normalizedCondition)
		}

		val regexPattern = Regex.escape(normalizedCondition).replace("\\*", ".*")
		return Regex(regexPattern, RegexOption.DOT_MATCHES_ALL).containsMatchIn(normalizedTarget)
	}

	private fun normalizePhone(rawDestination: String): String {
		val trimmed = rawDestination.trim()
		if (trimmed.isEmpty()) {
			return ""
		}

		val hasLeadingPlus = trimmed.startsWith("+")
		val digitsOnly = trimmed.filter { it.isDigit() }
		if (digitsOnly.length !in 7..15) {
			return ""
		}

		return if (hasLeadingPlus) "+$digitsOnly" else digitsOnly
	}

	private fun buildSmsForwardedMessage(
		messageType: String,
		notifTitle: String,
		body: String,
	): String {
		val cleanBody = body.trim()
		if (messageType != "notification") {
			return cleanBody.ifBlank { "(본문 없음)" }
		}

		val cleanTitle = notifTitle.trim()
		return when {
			cleanTitle.isEmpty() -> cleanBody.ifBlank { "(본문 없음)" }
			cleanBody.isEmpty() || cleanBody == cleanTitle -> cleanTitle
			else -> "$cleanTitle\n$cleanBody"
		}
	}

	private fun buildUrlForwardedMessage(body: String): String {
		return body.ifBlank { "(본문 없음)" }
	}

	private fun sendSms(
		context: Context,
		destination: String,
		body: String,
		metadata: ForwardingMetadata,
	) {
		runCatching {
			MmsSender.send(context, destination, body, metadata)
		}.onFailure { error ->
			Log.e(forwardingTag, "Failed to forward message to $destination", error)
		}
	}

	internal fun normalizeAddressForMatch(raw: String, keepWildcard: Boolean): String {
		val trimmed = raw.trim()
		if (trimmed.isEmpty()) {
			return ""
		}

		val filtered = buildString(trimmed.length) {
			trimmed.forEach { ch ->
				if (ch.isDigit() || (keepWildcard && ch == '*')) {
					append(ch)
				}
			}
		}

		// 영문/알파뉴메릭 발신자(예: Google, Apple)처럼 숫자가 없는 경우 원문을 대소문자 무시 형태로 유지합니다.
		if (filtered.none { it.isDigit() }) {
			return trimmed.lowercase()
		}

		if (filtered.startsWith("820") && filtered.length >= 10) {
			return filtered.drop(2)
		}
		if (filtered.startsWith("82") && filtered.length >= 9) {
			return "0${filtered.drop(2)}"
		}

		return filtered
	}
}

private fun JSONObject.optStringList(key: String): List<String> {
	val array = optJSONArray(key) ?: return emptyList()
	val result = mutableListOf<String>()
	for (index in 0 until array.length()) {
		val value = array.optString(index, "").trim()
		if (value.isNotEmpty()) {
			result.add(value)
		}
	}
	return result
}
