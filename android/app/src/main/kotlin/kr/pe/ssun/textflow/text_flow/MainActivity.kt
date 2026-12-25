package kr.pe.ssun.textflow.text_flow

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.text.Collator
import java.util.Locale
import java.util.concurrent.Executors

private const val smsEventsChannel = "textflow/sms_events"
private const val forwardingProgressChannel = "textflow/forwarding_progress"
private const val smsStoreChannel = "textflow/sms_store"
private const val filterConfigChannel = "textflow/filter_config"
private const val systemControlChannel = "textflow/system_control"
private const val forwardingHistoryChannel = "textflow/forwarding_history"

private const val smsStoreName = "textflow_sms_store"
private const val keyAddress = "address"
private const val keyBody = "body"
private const val keyReceivedAt = "receivedAt"
private const val keyMessageType = "messageType"
private const val mainActivityTag = "TextFlowMainActivity"

object SmsStorage {
	fun save(context: Context, event: Map<String, Any?>) {
		context.getSharedPreferences(smsStoreName, Context.MODE_PRIVATE)
			.edit()
			.putString(keyMessageType, event[keyMessageType] as? String ?: "sms")
			.putString(keyAddress, event[keyAddress] as? String ?: "알 수 없음")
			.putString(keyBody, event[keyBody] as? String ?: "")
			.putLong(
				keyReceivedAt,
				when (val value = event[keyReceivedAt]) {
					is Long -> value
					is Int -> value.toLong()
					is Number -> value.toLong()
					is String -> value.toLongOrNull() ?: System.currentTimeMillis()
					else -> System.currentTimeMillis()
				}
			)
			.apply()
	}

	fun latest(context: Context): Map<String, Any?>? {
		val prefs = context.getSharedPreferences(smsStoreName, Context.MODE_PRIVATE)
		if (!prefs.contains(keyReceivedAt)) {
			return null
		}

		return mapOf(
			keyMessageType to (prefs.getString(keyMessageType, "sms") ?: "sms"),
			keyAddress to (prefs.getString(keyAddress, "알 수 없음") ?: "알 수 없음"),
			keyBody to (prefs.getString(keyBody, "") ?: ""),
			keyReceivedAt to prefs.getLong(keyReceivedAt, System.currentTimeMillis())
		)
	}
}

object SmsEventBridge {
	private const val MAX_PENDING_EVENTS = 50
	private val mainHandler = Handler(Looper.getMainLooper())
	private var eventSink: EventChannel.EventSink? = null
	private val pendingEvents = mutableListOf<Map<String, Any?>>()

	fun attachSink(sink: EventChannel.EventSink?) {
		mainHandler.post {
			eventSink = sink

			if (sink != null && pendingEvents.isNotEmpty()) {
				pendingEvents.forEach(sink::success)
				pendingEvents.clear()
			}
		}
	}

	fun dispatch(event: Map<String, Any?>) {
		mainHandler.post {
			val sink = eventSink
			if (sink != null) {
				sink.success(event)
			} else {
				if (pendingEvents.size >= MAX_PENDING_EVENTS) {
					pendingEvents.removeAt(0)
				}
				pendingEvents.add(event)
			}
		}
	}
}

class MainActivity : FlutterActivity() {
	private val mainHandler = Handler(Looper.getMainLooper())
	private val ioExecutor = Executors.newSingleThreadExecutor { runnable ->
		Thread(runnable, "TextFlowMainIo")
	}

	override fun onDestroy() {
		ioExecutor.shutdown()
		super.onDestroy()
	}

	override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
		super.configureFlutterEngine(flutterEngine)

		EventChannel(flutterEngine.dartExecutor.binaryMessenger, smsEventsChannel)
			.setStreamHandler(
				object : EventChannel.StreamHandler {
					override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
						SmsEventBridge.attachSink(events)
					}

					override fun onCancel(arguments: Any?) {
						SmsEventBridge.attachSink(null)
					}
				}
			)

		EventChannel(flutterEngine.dartExecutor.binaryMessenger, forwardingProgressChannel)
			.setStreamHandler(
				object : EventChannel.StreamHandler {
					override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
						ForwardingProgressBridge.attachSink(events)
					}

					override fun onCancel(arguments: Any?) {
						ForwardingProgressBridge.attachSink(null)
					}
				}
			)

		MethodChannel(flutterEngine.dartExecutor.binaryMessenger, smsStoreChannel)
			.setMethodCallHandler { call, result ->
				when (call.method) {
					"getLatestMessage" -> result.success(SmsStorage.latest(applicationContext))
					"getLatestSms" -> result.success(SmsStorage.latest(applicationContext))
					else -> result.notImplemented()
				}
			}

		MethodChannel(flutterEngine.dartExecutor.binaryMessenger, filterConfigChannel)
			.setMethodCallHandler { call, result ->
				when (call.method) {
					"setFilters" -> {
						val filters = call.arguments as? List<*> ?: emptyList<Any?>()
						FilterConfigStorage.saveFilters(applicationContext, filters)
						result.success(true)
					}
					"getFilters" -> {
						val filters = FilterConfigStorage.loadFilters(applicationContext)
						result.success(filters.map { it.toChannelMap() })
					}
					else -> result.notImplemented()
				}
			}

		MethodChannel(flutterEngine.dartExecutor.binaryMessenger, systemControlChannel)
			.setMethodCallHandler { call, result ->
				when (call.method) {
					"getReliabilityStatus" -> {
						result.success(buildReliabilityStatus())
					}
					"requestIgnoreBatteryOptimizations" -> {
						val launched = openBatteryOptimizationSettings()
						result.success(launched)
					}
					"setMonitorServiceEnabled" -> {
						val enabled = call.arguments as? Boolean ?: false
						MonitorServicePrefs.setEnabled(applicationContext, enabled)
						val operationResult = runCatching {
							if (enabled) {
								SmsMonitorService.start(applicationContext)
							} else {
								SmsMonitorService.stop(applicationContext)
							}
						}
						if (operationResult.isFailure) {
							val error = operationResult.exceptionOrNull()
							Log.e(mainActivityTag, "감지 서비스 상태 변경 실패 (enabled=$enabled)", error)
							MonitorServicePrefs.setEnabled(applicationContext, SmsMonitorService.isRunning())
							result.error("SERVICE_ERROR", error?.message ?: "서비스 시작/중지 실패", null)
						} else {
							result.success(buildReliabilityStatus())
						}
					}
					"seedMmsWatermark" -> {
						ioExecutor.execute {
							MmsInboxProcessor.seedWatermarkIfNeeded(applicationContext)
						}
						result.success(true)
					}
					"openNotificationListenerSettings" -> {
						val launched = openNotificationListenerSettings()
						result.success(launched)
					}
					"requestNotificationListenerRebind" -> {
						AppNotificationListenerService.requestRebindIfNeeded(applicationContext)
						result.success(buildReliabilityStatus())
					}
					"getInstalledApps" -> {
						ioExecutor.execute {
							val apps = runCatching { queryInstalledLaunchableApps() }
								.onFailure { error ->
									Log.e(mainActivityTag, "설치된 앱 목록 조회 실패", error)
								}
								.getOrDefault(emptyList())
							mainHandler.post {
								runCatching { result.success(apps) }
							}
						}
					}
					else -> result.notImplemented()
				}
			}

		MethodChannel(flutterEngine.dartExecutor.binaryMessenger, forwardingHistoryChannel)
			.setMethodCallHandler { call, result ->
				when (call.method) {
					"getHistory" -> {
						val entries = ForwardingHistoryStorage.loadAll(applicationContext)
						result.success(entries.map { it.toChannelMap() })
					}
					"clearHistory" -> {
						ForwardingHistoryStorage.clear(applicationContext)
						result.success(true)
					}
					else -> result.notImplemented()
				}
			}
	}

	private fun buildReliabilityStatus(): Map<String, Any> {
		val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager
		val isBatteryIgnored = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
			powerManager?.isIgnoringBatteryOptimizations(packageName) == true
		} else {
			true
		}

		return mapOf(
			"isBatteryOptimizationIgnored" to isBatteryIgnored,
			"isMonitorServiceEnabled" to MonitorServicePrefs.isEnabled(applicationContext),
			"isMonitorServiceRunning" to SmsMonitorService.isRunning(),
			"isNotificationAccessGranted" to AppNotificationListenerService.isAccessGranted(applicationContext),
			"isNotificationListenerConnected" to AppNotificationListenerService.isConnected(),
		)
	}

	private fun openNotificationListenerSettings(): Boolean {
		val action = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) {
			Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS
		} else {
			"android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS"
		}
		val intent = Intent(action)
		return runCatching {
			startActivity(intent)
			true
		}.onFailure { error ->
			Log.e(mainActivityTag, "알림 접근 설정 화면 열기 실패", error)
		}.getOrDefault(false)
	}

	private fun queryInstalledLaunchableApps(): List<Map<String, String>> {
		val pm = packageManager
		val mainIntent = Intent(Intent.ACTION_MAIN, null).apply {
			addCategory(Intent.CATEGORY_LAUNCHER)
		}
		val resolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
			pm.queryIntentActivities(mainIntent, PackageManager.ResolveInfoFlags.of(0L))
		} else {
			@Suppress("DEPRECATION")
			pm.queryIntentActivities(mainIntent, 0)
		}

		val byPackage = LinkedHashMap<String, String>()
		resolved.forEach { info ->
			val pkg = info.activityInfo?.packageName?.trim().orEmpty()
			if (pkg.isEmpty() || pkg == packageName || byPackage.containsKey(pkg)) {
				return@forEach
			}
			val label = runCatching {
				info.loadLabel(pm)?.toString()?.trim().orEmpty()
			}.getOrDefault("")
			byPackage[pkg] = label.ifEmpty { pkg }
		}

		val collator = Collator.getInstance(Locale.getDefault()).apply {
			strength = Collator.PRIMARY
		}
		return byPackage.entries
			.sortedWith { a, b ->
				val cmp = collator.compare(a.value, b.value)
				if (cmp != 0) cmp else a.key.compareTo(b.key)
			}
			.map { (pkg, name) ->
				mapOf(
					"packageName" to pkg,
					"appName" to name,
				)
			}
	}

	private fun openBatteryOptimizationSettings(): Boolean {
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
			return false
		}

		val directIntent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
			data = Uri.parse("package:$packageName")
		}
		val launchedDirect = runCatching {
			startActivity(directIntent)
			true
		}.getOrDefault(false)
		if (launchedDirect) {
			return true
		}

		val fallbackIntent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
		return runCatching {
			startActivity(fallbackIntent)
			true
		}.onFailure { error ->
			Log.e(mainActivityTag, "배터리 최적화 설정 화면 열기 실패", error)
		}.getOrDefault(false)
	}
}

private fun ForwardingFilterConfig.toChannelMap(): Map<String, Any?> {
	return mapOf(
		"id" to id,
		"title" to title,
		"enabled" to enabled,
		"allowSms" to allowSms,
		"allowMms" to allowMms,
		"allowNotification" to allowNotification,
		"appPackages" to appPackages,
		"forwardAll" to forwardAll,
		"ignoreCase" to ignoreCase,
		"useWildcard" to useWildcard,
		"senderConditions" to senderConditions,
		"messageConditions" to messageConditions,
		"destinations" to destinations,
		"keepHistory" to keepHistory,
		"notifyResult" to notifyResult,
	)
}
