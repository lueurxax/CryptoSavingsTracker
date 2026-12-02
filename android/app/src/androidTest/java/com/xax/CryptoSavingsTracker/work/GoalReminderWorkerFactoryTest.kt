package com.xax.CryptoSavingsTracker.work

import androidx.hilt.work.HiltWorkerFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.work.WorkerParameters
import dagger.hilt.android.testing.HiltAndroidRule
import dagger.hilt.android.testing.HiltAndroidTest
import io.mockk.mockk
import javax.inject.Inject
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@HiltAndroidTest
@RunWith(AndroidJUnit4::class)
class GoalReminderWorkerFactoryTest {

    @get:Rule
    val hiltRule = HiltAndroidRule(this)

    @Inject lateinit var workerFactory: HiltWorkerFactory

    @Test
    fun hiltCreatesGoalReminderWorkerByClassName() {
        hiltRule.inject()
        val context = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext
        val worker = workerFactory.createWorker(context, GoalReminderWorker::class.java.name, mockk<WorkerParameters>())

        assertTrue("Hilt must create the goal reminder worker by class name", worker is GoalReminderWorker)
    }
}
