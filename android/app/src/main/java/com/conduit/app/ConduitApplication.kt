package com.conduit.app

import android.app.Activity
import android.app.Application
import android.os.Bundle
import java.util.concurrent.atomic.AtomicInteger

class ConduitApplication : Application() {
    companion object {
        private val resumedCount = AtomicInteger(0)

        val isAppInForeground: Boolean
            get() = resumedCount.get() > 0
    }

    override fun onCreate() {
        super.onCreate()
        registerActivityLifecycleCallbacks(object : ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityResumed(activity: Activity) {
                resumedCount.incrementAndGet()
            }

            override fun onActivityPaused(activity: Activity) {
                resumedCount.updateAndGet { cur -> maxOf(0, cur - 1) }
            }

            override fun onActivityStopped(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
    }
}
