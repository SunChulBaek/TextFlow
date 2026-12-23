package kr.pe.ssun.textflow.text_flow

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * 필터별 실시간 메시지 전달 진행 상태를 Flutter UI로 스트리밍합니다.
 * 앱이 실행 중일 때 매칭된 필터 카드의 테두리 프로그레스 애니메이션을 구동하는 데 사용됩니다.
 */
object ForwardingProgressBridge {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null

    fun attachSink(sink: EventChannel.EventSink?) {
        mainHandler.post {
            eventSink = sink
        }
    }

    fun dispatch(
        runId: String,
        filterId: Int,
        filterTitle: String,
        phase: String,
        completedTargets: Int,
        totalTargets: Int,
    ) {
        val payload = mapOf(
            "runId" to runId,
            "filterId" to filterId,
            "filterTitle" to filterTitle,
            "phase" to phase,
            "completedTargets" to completedTargets,
            "totalTargets" to totalTargets,
            "timestamp" to System.currentTimeMillis(),
        )
        mainHandler.post {
            eventSink?.success(payload)
        }
    }
}

/**
 * 한 번의 필터 매칭 실행(runId)에서 여러 포워딩 대상(전화번호/URL)의
 * 시작 → 진행 → 완료/실패 상태를 집계해 ForwardingProgressBridge로 발행합니다.
 */
object ForwardingRunTracker {
    const val PHASE_STARTED = "started"
    const val PHASE_PROGRESS = "progress"
    const val PHASE_COMPLETED = "completed"
    const val PHASE_FAILED = "failed"

    private const val STALE_RUN_TTL_MS = 60_000L

    private class ActiveRun(
        val runId: String,
        val filterId: Int,
        val filterTitle: String,
        val totalTargets: Int,
        val createdAtMs: Long = System.currentTimeMillis(),
        val completedCount: AtomicInteger = AtomicInteger(0),
        val hasFailure: AtomicBoolean = AtomicBoolean(false),
    )

    private val activeRuns = ConcurrentHashMap<String, ActiveRun>()

    fun startRun(filterId: Int, filterTitle: String, totalTargets: Int): String {
        pruneStaleRuns()
        val runId = UUID.randomUUID().toString()
        val safeTotal = totalTargets.coerceAtLeast(1)
        activeRuns[runId] = ActiveRun(
            runId = runId,
            filterId = filterId,
            filterTitle = filterTitle,
            totalTargets = safeTotal,
        )
        ForwardingProgressBridge.dispatch(
            runId = runId,
            filterId = filterId,
            filterTitle = filterTitle,
            phase = PHASE_STARTED,
            completedTargets = 0,
            totalTargets = safeTotal,
        )
        return runId
    }

    fun markTargetFinished(runId: String?, success: Boolean) {
        if (runId.isNullOrBlank()) {
            return
        }
        val run = activeRuns[runId] ?: return
        if (!success) {
            run.hasFailure.set(true)
        }

        val done = run.completedCount.incrementAndGet().coerceAtMost(run.totalTargets)
        if (done >= run.totalTargets) {
            activeRuns.remove(runId)
            val finalPhase = if (run.hasFailure.get()) PHASE_FAILED else PHASE_COMPLETED
            ForwardingProgressBridge.dispatch(
                runId = run.runId,
                filterId = run.filterId,
                filterTitle = run.filterTitle,
                phase = finalPhase,
                completedTargets = run.totalTargets,
                totalTargets = run.totalTargets,
            )
        } else {
            ForwardingProgressBridge.dispatch(
                runId = run.runId,
                filterId = run.filterId,
                filterTitle = run.filterTitle,
                phase = PHASE_PROGRESS,
                completedTargets = done,
                totalTargets = run.totalTargets,
            )
        }
    }

    private fun pruneStaleRuns() {
        val cutoff = System.currentTimeMillis() - STALE_RUN_TTL_MS
        activeRuns.entries.removeIf { it.value.createdAtMs < cutoff }
    }
}
