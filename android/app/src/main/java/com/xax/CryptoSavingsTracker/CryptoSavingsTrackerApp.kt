package com.xax.CryptoSavingsTracker

import android.app.Application
import android.util.Log
import androidx.hilt.work.HiltWorkerFactory
import androidx.work.Configuration
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkQuery
import androidx.work.await
import dagger.hilt.android.HiltAndroidApp
import javax.inject.Inject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

@HiltAndroidApp
class CryptoSavingsTrackerApp : Application(), Configuration.Provider {

    @Inject lateinit var workerFactory: HiltWorkerFactory

    override val workManagerConfiguration: Configuration
        get() = Configuration.Builder()
            .setWorkerFactory(workerFactory)
            .build()

    override fun onCreate() {
        super.onCreate()
        val migrations = getSharedPreferences("work_migrations", MODE_PRIVATE)
        val migration = "retired_monthly_automation_cancelled"
        if (migrations.getBoolean(migration, false)) return

        CoroutineScope(Dispatchers.IO).launch {
            try {
                val workManager = WorkManager.getInstance(this@CryptoSavingsTrackerApp)
                val pending = WorkQuery.fromStates(
                    WorkInfo.State.ENQUEUED, WorkInfo.State.RUNNING, WorkInfo.State.BLOCKED
                )
                workManager.getWorkInfosFlow(pending).first()
                    .filter { it.workerClassName in retiredMonthWorkers }
                    .forEach { workManager.cancelWorkById(it.id).await() }
                migrations.edit().putBoolean(migration, true).apply()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                Log.w("CryptoSavingsTracker", "Could not cancel retired monthly automation", error)
            }
        }
    }

    private companion object {
        val retiredMonthWorkers = setOf(
            "com.xax.CryptoSavingsTracker.work.AutomationCheckWorker",
            "com.xax.CryptoSavingsTracker.work.AutoStartWorker",
            "com.xax.CryptoSavingsTracker.work.AutoCompleteWorker"
        )
    }
}
