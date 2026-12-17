package com.example.camport

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CameraRoutePolicyTest {
    private fun observation(
        ssid: String? = null,
        wifi: Boolean = true,
        internet: Boolean = false,
        validated: Boolean = false,
        hasIpv4: Boolean = true,
    ) = JoinObservation(
        JoinCandidate(
            wifi = wifi,
            ssid = ssid,
            internet = internet,
            validated = validated,
        ),
        hasIpv4 = hasIpv4,
    )

    private fun join(
        ssid: String? = null,
        requestedSsid: String? = "DIRECT-test",
        wifi: Boolean = true,
        internet: Boolean = false,
        validated: Boolean = false,
        hasIpv4: Boolean = true,
    ) = CameraRoutePolicy.matchesJoin(
        observation = observation(ssid, wifi, internet, validated, hasIpv4),
        requestedSsid = requestedSsid,
    )

    @Test
    fun redactedSsidOnNonHiddenCameraRequestAllowsDiscovery() {
        assertTrue(
            "Exact camera Wi-Fi request with redacted SSID returned route_mismatch",
            join(),
        )
    }

    @Test
    fun readableSsidRequiresAnExactMatch() {
        assertTrue(join(ssid = "DIRECT-test"))
        assertFalse(join(ssid = "DIRECT-other"))
    }

    @Test
    fun redactedSsidDoesNotRequireASonyNamePrefix() {
        assertTrue(join(requestedSsid = "Camera"))
    }

    @Test
    fun redactedSsidIsInsufficientOutsideTheRequestedLocalWifi() {
        assertFalse(join(wifi = false))
        assertFalse(join(internet = true))
        assertFalse(join(validated = true))
        assertFalse(join(hasIpv4 = false))
        assertFalse(join(requestedSsid = null))
        assertFalse(join(requestedSsid = " "))
    }

    @Test
    fun unrelatedWifiCannotUseRequestOrGatewayAsProofOfIdentity() {
        assertFalse(CameraRoutePolicy.matches(null, "DIRECT-test", false, true, false))
        assertFalse(CameraRoutePolicy.matches("DIRECT-other", "DIRECT-test", false, true, false))
        assertFalse(CameraRoutePolicy.matches("DIRECT-test", "DIRECT-test", false, false, false))
    }

    @Test
    fun onlyTheAssociatedCandidateContributesCapabilities() {
        val attempt = JoinAttempt<String>()
        attempt.begin(1, "DIRECT-test")
        assertTrue(attempt.onAvailable(1, "associated"))
        assertFalse(
            attempt.onCapabilities(
                1,
                "unrelated",
                JoinCandidate(true, null, false, false),
            ),
        )
        assertFalse(attempt.onLinkProperties(1, "unrelated", true))
        assertFalse(attempt.onLost(1, "unrelated"))
        assertTrue(attempt.onLinkProperties(1, "associated", true))
        assertTrue(
            attempt.onCapabilities(
                1,
                "associated",
                JoinCandidate(true, null, false, false),
            ),
        )
        assertTrue(attempt.matches() == true)
    }

    @Test
    fun selectedNetworkOnlyReusesRequestSsidWithoutOverridingConflicts() {
        val attempt = JoinAttempt<String>()
        attempt.begin(1, "DIRECT-test")
        assertTrue(attempt.onAvailable(1, "selected"))
        assertTrue(
            attempt.onCapabilities(
                1,
                "selected",
                JoinCandidate(true, null, false, false),
            ),
        )
        assertTrue(attempt.onLinkProperties(1, "selected", true))
        assertTrue(attempt.matches() == true)
        attempt.finish()

        assertFalse(attempt.accepts(1))
        assertNull(attempt.matches())
        fun prepare(
            network: String?,
            selected: String?,
            ssid: String? = null,
            reachable: Boolean? = null,
        ) = CameraRoutePolicy.matches(
            ssid = ssid,
            expectedSsid = "DIRECT-test",
            expectedHidden = false,
            hostReachable = reachable,
            validated = false,
            selectedRequestSsid = attempt.requestedSsidForSelected(selected, network),
        )
        assertTrue(prepare("selected", "selected"))
        assertTrue(prepare("selected", "selected", reachable = true))
        assertFalse(prepare("other", "selected"))
        assertFalse(prepare("selected", "selected", ssid = "DIRECT-other"))
        assertFalse(prepare("selected", "selected", reachable = false))
    }

    @Test
    fun staleRequestCallbacksCannotCompleteACancelledOrReplacementRequest() {
        val attempt = JoinAttempt<String>()
        attempt.begin(1, "DIRECT-one")
        assertTrue(attempt.onAvailable(1, "old"))
        attempt.clear()
        attempt.begin(2, "DIRECT-two")

        assertFalse(attempt.onAvailable(1, "old"))
        assertFalse(
            attempt.onCapabilities(
                1,
                "old",
                JoinCandidate(true, "DIRECT-one", false, false),
            ),
        )
        assertFalse(attempt.onLinkProperties(1, "old", true))
        assertFalse(attempt.onLost(1, "old"))
        assertTrue(attempt.accepts(2))
        assertNull(attempt.candidateNetwork)
        assertNull(attempt.matches())

        assertTrue(attempt.onAvailable(2, "new"))
        assertTrue(attempt.onLinkProperties(2, "new", true))
        assertTrue(
            attempt.onCapabilities(
                2,
                "new",
                JoinCandidate(true, "DIRECT-two", false, false),
            ),
        )
        assertTrue(attempt.matches() == true)
        assertTrue(attempt.onLost(2, "new"))
        assertNull(attempt.candidateNetwork)
        assertFalse(attempt.onLost(1, "old"))
        assertTrue(attempt.accepts(2))
    }

    @Test
    fun releaseClearsRequestSsidAndCompletionStopsAcceptingCallbacks() {
        val attempt = JoinAttempt<String>()
        attempt.begin(7, "DIRECT-test")
        attempt.finish()
        assertNull(attempt.generation)
        assertFalse(attempt.accepts(7))
        assertEquals(
            "DIRECT-test",
            attempt.requestedSsidForSelected("selected", "selected"),
        )
        attempt.clear()
        assertNull(attempt.requestedSsid)
        assertNull(attempt.requestedSsidForSelected("selected", "selected"))
        assertFalse(attempt.onAvailable(7, "selected"))
    }
}
