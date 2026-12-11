package com.migestor.shared.apple

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch

/**
 * Provides a main-thread CoroutineScope backed by a [SupervisorJob] so an
 * uncaught child exception cannot poison sibling collectors on Apple platforms.
 */
object AppleCoroutineScopes {
    fun createMainScope(): CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
}

/**
 * Handle returned to Swift for cancelling an active Kotlin [Flow] collection
 * when the owning Swift `AsyncStream` / `Task` terminates.
 */
class CancellableFlowHandle(private val job: Job) {
    fun cancel() {
        job.cancel()
    }
}

object AppleFlowCollectorBridge {
    fun collect(
        flow: Flow<Any?>,
        onEach: (Any?) -> Unit,
        onCompletion: (Throwable?) -> Unit
    ): CancellableFlowHandle {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        val job = scope.launch {
            try {
                flow.collect { value ->
                    onEach(value)
                }
                onCompletion(null)
            } catch (t: Throwable) {
                onCompletion(t)
            } finally {
                scope.cancel()
            }
        }
        return CancellableFlowHandle(job)
    }
}
