package com.example.camport

internal class CameraRoutePolicy {
    private var page = false
    private var preparation = false
    private var transfer = false
    var generation = 0L
        private set

    val needed get() = page || preparation || transfer
    val transferring get() = transfer

    fun nextGeneration(): Long = ++generation

    fun pageActive(active: Boolean) {
        page = active
    }

    fun prepared() {
        preparation = true
    }

    fun clearForeground() {
        page = false
        preparation = false
    }

    fun clearPreparation() {
        preparation = false
    }

    fun transferActive(active: Boolean) {
        transfer = active
    }

    fun reset() {
        page = false
        preparation = false
        transfer = false
    }

    companion object {
        fun matches(
            ssid: String?,
            expectedSsid: String?,
            expectedHidden: Boolean,
            hostReachable: Boolean?,
            validated: Boolean,
        ): Boolean {
            if (hostReachable == false) return false
            if (expectedSsid != null) {
                if (ssid != null) return ssid == expectedSsid
                return expectedHidden && hostReachable == true && !validated
            }
            return hostReachable == true && !validated
        }

        fun internetMode(validated: Boolean, originalWifi: Boolean, cellular: Boolean): String = when {
            !validated -> "fallback"
            originalWifi -> "parallel"
            cellular -> "cellular"
            else -> "other"
        }
    }
}
