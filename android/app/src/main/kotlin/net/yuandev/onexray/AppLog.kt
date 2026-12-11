package net.yuandev.onexray

import android.content.Context
import android.content.pm.ApplicationInfo
import com.elvishew.xlog.LogConfiguration
import com.elvishew.xlog.LogLevel
import com.elvishew.xlog.XLog
import com.elvishew.xlog.printer.Printer

/** Initializes Kotlin XLog once per process, matching Dart and Swift release silence. */
object AppLog {
    @Volatile
    private var initialized = false

    @Volatile
    internal var initCount: Int = 0
        private set

    fun init(context: Context) {
        initInternal(context)
    }

    internal fun init(context: Context, vararg printers: Printer) {
        initInternal(context, *printers)
    }

    private fun initInternal(context: Context, vararg printers: Printer) {
        if (initialized) return
        synchronized(this) {
            if (initialized) return
            val level = logLevel(context)
            if (printers.isEmpty()) {
                XLog.init(level)
            } else {
                val config = LogConfiguration.Builder().logLevel(level).build()
                XLog.init(config, *printers)
            }
            initCount += 1
            initialized = true
        }
    }

    internal fun logLevel(context: Context): Int =
        if ((context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0) {
            LogLevel.ALL
        } else {
            LogLevel.NONE
        }

    internal fun resetForTest() {
        synchronized(this) {
            initialized = false
            initCount = 0
        }
    }
}
