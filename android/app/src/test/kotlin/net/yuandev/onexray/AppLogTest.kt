package net.yuandev.onexray

import android.app.Application
import android.content.pm.ApplicationInfo
import com.elvishew.xlog.LogLevel
import com.elvishew.xlog.XLog
import com.elvishew.xlog.printer.Printer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [29, 34], application = Application::class)
class AppLogTest {
    @Before
    fun setUp() {
        AppLog.resetForTest()
        ShadowLog.clear()
    }

    @After
    fun tearDown() {
        AppLog.resetForTest()
        ShadowLog.clear()
    }

    @Test
    fun selectsLogLevelFromDebuggableFlag() {
        val context = RuntimeEnvironment.getApplication()
        val originalFlags = context.applicationInfo.flags
        try {
            context.applicationInfo.flags = originalFlags or ApplicationInfo.FLAG_DEBUGGABLE
            assertEquals(LogLevel.ALL, AppLog.logLevel(context))

            context.applicationInfo.flags =
                originalFlags and ApplicationInfo.FLAG_DEBUGGABLE.inv()
            assertEquals(LogLevel.NONE, AppLog.logLevel(context))
        } finally {
            context.applicationInfo.flags = originalFlags
        }
    }

    @Test
    fun nonDebuggableContextSuppressesAllXLogOutput() {
        val context = RuntimeEnvironment.getApplication()
        val originalFlags = context.applicationInfo.flags
        try {
            context.applicationInfo.flags =
                originalFlags and ApplicationInfo.FLAG_DEBUGGABLE.inv()
            val captured = mutableListOf<Triple<Int, String?, String?>>()
            val printer = Printer { level, tag, msg ->
                captured.add(Triple(level, tag, msg))
            }

            AppLog.init(context, printer)
            XLog.v("release-verbose")
            XLog.d("release-debug")
            XLog.i("release-info")
            XLog.w("release-warn")
            XLog.e("release-error")
            assertTrue(captured.isEmpty())

            // Also verify the default AndroidPrinter production path emits nothing to logcat.
            AppLog.resetForTest()
            AppLog.init(context)
            ShadowLog.clear()
            XLog.d("release-shadow-debug")
            XLog.w("release-shadow-warn")
            XLog.e("release-shadow-error")
            assertTrue(ShadowLog.getLogs().isEmpty())
        } finally {
            context.applicationInfo.flags = originalFlags
        }
    }

    @Test
    fun debuggableContextEmitsXLogOutput() {
        val context = RuntimeEnvironment.getApplication()
        val originalFlags = context.applicationInfo.flags
        try {
            context.applicationInfo.flags = originalFlags or ApplicationInfo.FLAG_DEBUGGABLE
            val captured = mutableListOf<Pair<Int, String>>()
            val printer = Printer { level, _, msg ->
                captured.add(level to msg.orEmpty())
            }

            AppLog.init(context, printer)
            XLog.d("debug-entry")
            XLog.w("warn-entry")
            XLog.e("error-entry")
            assertEquals(
                listOf(LogLevel.DEBUG, LogLevel.WARN, LogLevel.ERROR),
                captured.map { it.first }
            )
            assertTrue(captured[0].second.contains("debug-entry"))
            assertTrue(captured[1].second.contains("warn-entry"))
            assertTrue(captured[2].second.contains("error-entry"))

            AppLog.resetForTest()
            AppLog.init(context)
            ShadowLog.clear()
            XLog.d("debug-shadow-entry")
            assertTrue(ShadowLog.getLogs().any { it.msg?.contains("debug-shadow-entry") == true })
        } finally {
            context.applicationInfo.flags = originalFlags
        }
    }

    @Test
    fun concurrentAndRepeatedInitOnlyInitializesXLogOnce() {
        val context = RuntimeEnvironment.getApplication()
        val originalFlags = context.applicationInfo.flags
        val executor = Executors.newFixedThreadPool(8)
        try {
            context.applicationInfo.flags = originalFlags or ApplicationInfo.FLAG_DEBUGGABLE
            val firstCaptured = mutableListOf<String>()
            val secondCaptured = mutableListOf<String>()
            val firstPrinter = Printer { _, _, msg ->
                synchronized(firstCaptured) { firstCaptured.add(msg.orEmpty()) }
            }
            val secondPrinter = Printer { _, _, msg ->
                synchronized(secondCaptured) { secondCaptured.add(msg.orEmpty()) }
            }

            val startGate = CountDownLatch(1)
            val doneGate = CountDownLatch(8)
            repeat(8) {
                executor.execute {
                    try {
                        startGate.await()
                        AppLog.init(context, firstPrinter)
                    } finally {
                        doneGate.countDown()
                    }
                }
            }
            startGate.countDown()
            assertTrue(doneGate.await(5, TimeUnit.SECONDS))
            assertEquals(1, AppLog.initCount)

            ShadowLog.clear()
            AppLog.init(context, secondPrinter)
            AppLog.init(context)
            assertEquals(1, AppLog.initCount)
            assertTrue(
                ShadowLog.getLogs().none {
                    it.msg?.contains("already initialized", ignoreCase = true) == true
                }
            )

            XLog.d("after-second-init")
            assertTrue(firstCaptured.any { it.contains("after-second-init") })
            assertTrue(secondCaptured.isEmpty())
        } finally {
            executor.shutdownNow()
            context.applicationInfo.flags = originalFlags
        }
    }
}
