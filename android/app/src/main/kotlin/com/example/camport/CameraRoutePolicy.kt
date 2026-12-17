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
        fun matchesJoin(
            observation: JoinObservation,
            requestedSsid: String?,
        ): Boolean {
            if (!observation.candidate.wifi || !observation.hasIpv4) return false
            if (requestedSsid.isNullOrBlank()) return false
            if (observation.candidate.ssid != null) return observation.candidate.ssid == requestedSsid
            return !observation.candidate.internet && !observation.candidate.validated
        }

        fun matches(
            ssid: String?,
            expectedSsid: String?,
            expectedHidden: Boolean,
            hostReachable: Boolean?,
            validated: Boolean,
            selectedRequestSsid: String? = null,
        ): Boolean {
            if (hostReachable == false) return false
            if (expectedSsid != null) {
                val knownSsid = ssid ?: selectedRequestSsid
                if (knownSsid != null) return knownSsid == expectedSsid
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

internal data class JoinCandidate(
    val wifi: Boolean,
    val ssid: String?,
    val internet: Boolean,
    val validated: Boolean,
)

internal data class JoinObservation(
    val candidate: JoinCandidate,
    val hasIpv4: Boolean,
)

internal class JoinAttempt<T> {
    private var requestGeneration: Long? = null
    private var candidate: T? = null
    private var capabilities: JoinCandidate? = null
    private var hasIpv4 = false

    var requestedSsid: String? = null
        private set

    val generation get() = requestGeneration
    val candidateNetwork get() = candidate

    fun begin(generation: Long, ssid: String) {
        requestGeneration = generation
        requestedSsid = ssid
        candidate = null
        capabilities = null
        hasIpv4 = false
    }

    fun accepts(generation: Long): Boolean = requestGeneration == generation

    fun onAvailable(
        generation: Long,
        network: T,
    ): Boolean {
        if (!accepts(generation)) return false
        candidate = network
        capabilities = null
        hasIpv4 = false
        return true
    }

    fun onCapabilities(
        generation: Long,
        network: T,
        observed: JoinCandidate,
    ): Boolean {
        if (!accepts(generation)) return false
        if (candidate != null && candidate != network) return false
        candidate = network
        capabilities = observed
        return true
    }

    fun onLinkProperties(
        generation: Long,
        network: T,
        ipv4: Boolean,
    ): Boolean {
        if (!accepts(generation)) return false
        if (candidate != null && candidate != network) return false
        if (!ipv4) return false
        candidate = network
        hasIpv4 = true
        return true
    }

    fun onLost(
        generation: Long,
        network: T,
    ): Boolean {
        if (!accepts(generation) || candidate != network) return false
        candidate = null
        capabilities = null
        hasIpv4 = false
        return true
    }

    fun matches(): Boolean? {
        val candidate = candidate ?: return null
        val capabilities = capabilities ?: return null
        return CameraRoutePolicy.matchesJoin(
            observation = JoinObservation(capabilities, hasIpv4),
            requestedSsid = requestedSsid,
        )
    }

    fun requestedSsidForSelected(
        selected: T?,
        network: T?,
    ): String? = requestedSsid?.takeIf { selected != null && network == selected }

    fun finish() {
        requestGeneration = null
        candidate = null
        capabilities = null
        hasIpv4 = false
    }

    fun clear() {
        finish()
        requestedSsid = null
    }
}
