package kr.pe.ssun.textflow.text_flow

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.util.Log
import androidx.core.content.ContextCompat

private const val bootReceiverTag = "TextFlowBootReceiver"

/**
 * 기기 재부팅 또는 앱 업데이트 직후, 사용자가 백그라운드 감지 서비스를 활성화해 둔 경우
 * SmsMonitorService를 자동으로 다시 시작합니다.
 */
class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        val appContext = context?.applicationContext ?: return
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) {
            return
        }

        if (!MonitorServicePrefs.isEnabled(appContext)) {
            return
        }

        val hasReadSms = ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.READ_SMS,
        ) == PackageManager.PERMISSION_GRANTED
        if (!hasReadSms) {
            Log.w(bootReceiverTag, "READ_SMS 권한이 없어 감지 서비스 자동 시작을 건너뜁니다.")
            return
        }

        runCatching {
            SmsMonitorService.start(appContext)
            Log.i(bootReceiverTag, "부팅/업데이트 후 감지 서비스 자동 시작 완료 (action=$action)")
        }.onFailure { error ->
            Log.e(bootReceiverTag, "감지 서비스 자동 시작 실패 (action=$action)", error)
        }
    }
}
