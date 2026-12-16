package com.example.camport

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address
import java.net.InetAddress

internal class TransferNetwork(
    context: Context,
    private val onRouteChanged: (Map<String, Any?>) -> Unit,
    private val onLost: (Long) -> Unit,
) {
    private val connectivity = requireNotNull(context.getSystemService(ConnectivityManager::class.java))
    private val wifiManager = requireNotNull(context.applicationContext.getSystemService(WifiManager::class.java))
    private val main = Handler(Looper.getMainLooper())
    private val ownership = CameraRoutePolicy()
    private var selected: Network? = null
    private var requestedSsid: String? = null
    private var requestedHidden: Boolean = false
    private var previousBinding: Network? = null
    private var priorWifi: Network? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var monitorCallback: ConnectivityManager.NetworkCallback? = null
    private var lastRouteSignature: String? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var joinCompletion: ((Map<String, Any?>) -> Unit)? = null
    private var joinDeadline: Runnable? = null
    private var foreground = false
    private var joinGeneration: Long? = null
    private var joinCandidate: Network? = null
    private var joinCapabilities: NetworkCapabilities? = null
    private var joinLinkProperties: LinkProperties? = null

    val isJoining get() = joinCompletion != null
    val localOnlyConcurrencySupported: Boolean
        get() = Build.VERSION.SDK_INT >= 31 &&
            runCatching { wifiManager.isStaConcurrencyForLocalOnlyConnectionsSupported }.getOrDefault(false)

    fun joinCameraWifi(
        ssid: String,
        password: String,
        security: String,
        hidden: Boolean,
        completion: (Map<String, Any?>) -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < 29) {
            completion(failure("请在系统 Wi-Fi 设置中手动连接相机。", "unsupported"))
            return
        }
        if (security == "WEP") {
            completion(failure("Android 不支持自动加入 WEP 相机网络，请重新扫码或手动连接。", "wepUnsupported"))
            return
        }
        check(!isJoining && !ownership.transferring) { "A camera connection or transfer is in progress" }
        clearRoute("new_join")
        val generation = ownership.generation
        requestedSsid = ssid
        requestedHidden = hidden
        joinCompletion = completion
        joinGeneration = generation
        joinCandidate = null
        joinCapabilities = null
        joinLinkProperties = null
        val observer = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (generation != ownership.generation) return
                if (isJoining) {
                    joinCandidate = network
                    joinCapabilities = null
                    joinLinkProperties = null
                } else if (network == selected) {
                    scheduleRefresh(network, generation)
                }
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                if (generation != ownership.generation) return
                if (isJoining && (joinCandidate == null || network == joinCandidate)) {
                    joinCandidate = network
                    joinCapabilities = caps
                    scheduleJoinEvaluation(generation)
                } else if (!isJoining && network == selected) {
                    scheduleRefresh(network, generation)
                }
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                if (generation != ownership.generation) return
                if (isJoining && (joinCandidate == null || network == joinCandidate)) {
                    if (linkProperties.linkAddresses.none { it.address is Inet4Address }) return
                    joinCandidate = network
                    joinLinkProperties = linkProperties
                    scheduleJoinEvaluation(generation)
                } else if (!isJoining && network == selected) {
                    scheduleRefresh(network, generation)
                }
            }

            override fun onUnavailable() {
                if (generation == ownership.generation && isJoining) {
                    failJoin("相机 Wi-Fi 连接未获批准或不可用，请唤醒相机后重试。", "unavailable")
                }
            }

            override fun onLost(network: Network) {
                if (generation != ownership.generation) return
                if (joinCandidate == network) {
                    joinCandidate = null
                    joinCapabilities = null
                    joinLinkProperties = null
                }
                main.post {
                    if (generation != ownership.generation) return@post
                    if (isJoining && joinCandidate == null) {
                        failJoin("相机 Wi-Fi 已断开，请唤醒相机后重试。", "network_lost")
                    } else {
                        routeLost(network, generation)
                    }
                }
            }
        }
        callback = observer
        joinDeadline = Runnable {
            if (generation == ownership.generation && isJoining) {
                failJoin("连接相机 Wi-Fi 超时（45 秒），请唤醒相机后重试。", "timeout")
            }
        }.also { main.postDelayed(it, 45_000) }
        try {
            priorWifi = currentWifi()
            val specifier = WifiNetworkSpecifier.Builder()
                .setSsid(ssid)
                .setIsHiddenSsid(hidden)
                .apply { if (security == "WPA") setWpa2Passphrase(password) }
                .build()
            val request = cameraRequest().setNetworkSpecifier(specifier).build()
            connectivity.requestNetwork(request, observer, main, 45_000)
        } catch (_: RuntimeException) {
            failJoin("无法请求连接相机 Wi-Fi，请检查二维码和系统权限，或手动连接。", "request_failed")
        }
    }

    fun prepare(
        explicit: Boolean,
        canReplace: Boolean = true,
        expectedHost: String? = null,
        expectedSsid: String? = null,
        expectedHidden: Boolean = false,
    ): Map<String, Any?> {
        if (isJoining) return failure("正在连接相机 Wi-Fi，请等待系统确认。", "joining")
        if (!foreground && !ownership.transferring) {
            return failure("请回到前台继续连接相机。", "foregroundRequired")
        }
        val current = selected
        if (current != null) {
            if (matchesRoute(current, expectedHost, expectedSsid, expectedHidden)) {
                if (connectivity.boundNetworkForProcess != current && !connectivity.bindProcessToNetwork(current)) {
                    if (!ownership.transferring) clearRoute("retain_failed")
                    return failure("无法保持相机网络，请重新连接。", "bind_failed")
                }
                if (explicit) ownership.prepared()
                return rememberRoute(snapshot(current))
            }
            if (!canReplace || ownership.transferring) {
                return failure("相机网络与传输任务不匹配，请先暂停传输。", "route_mismatch")
            }
            clearRoute("route_mismatch")
        }
        if (!canReplace || ownership.transferring) {
            return failure("请先暂停传输再更换相机网络。", "transfer_active")
        }
        val candidates = wifiNetworks()
        if (candidates.isEmpty()) {
            return failure("请在系统 Wi-Fi 设置中手动连接相机 DIRECT 网络，再重试。", "no_wifi")
        }
        val chosen = candidates.singleOrNull {
            matchesRoute(it, expectedHost, expectedSsid, expectedHidden)
        }
            ?: return failure("无法确认当前相机 Wi-Fi，请选择已保存的相机、扫码或手动输入相机 IP。", "route_mismatch")
        return try {
            priorWifi = currentWifi()
            val generation = ownership.nextGeneration()
            bind(chosen)
            val observer = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    if (network == chosen) scheduleRefresh(network, generation)
                }

                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                    if (network == chosen) scheduleRefresh(network, generation)
                }

                override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                    if (network == chosen) scheduleRefresh(network, generation)
                }

                override fun onLost(network: Network) {
                    if (network == chosen && generation == ownership.generation) {
                        main.post { routeLost(network, generation) }
                    }
                }
            }
            val route = rememberRoute(snapshot(chosen))
            callback = observer
            connectivity.registerNetworkCallback(cameraRequest().build(), observer)
            if (explicit) ownership.prepared()
            route
        } catch (error: RuntimeException) {
            clearRoute("prepare_failed")
            throw error
        }
    }

    fun setCameraRouteActive(
        active: Boolean,
        expectedHost: String? = null,
        expectedSsid: String? = null,
        expectedHidden: Boolean = false,
    ): Map<String, Any?>? {
        ownership.pageActive(active)
        if (!active) {
            releaseIfIdle("page_left")
            return null
        }
        if (isJoining) return null
        val route = prepare(
            explicit = false,
            canReplace = !ownership.transferring,
            expectedHost = expectedHost,
            expectedSsid = expectedSsid,
            expectedHidden = expectedHidden,
        )
        if (selected != null || route["connected"] == true) return route
        return mapOf(
            "connected" to false,
            "reason" to "needs_reconnect",
            "message" to (route["message"] as? String ?: "相机网络已释放，请重新连接相机。"),
        )
    }

    fun resumeForeground() {
        foreground = true
        if (isJoining) {
            val generation = joinGeneration ?: ownership.generation
            scheduleJoinEvaluation(generation)
        }
    }

    fun suspendForeground() {
        foreground = false
        ownership.clearForeground()
        releaseIfIdle("background")
    }

    fun setServiceActive(active: Boolean, reason: String = "service_changed") {
        ownership.transferActive(active)
        if (!active) releaseIfIdle(reason)
    }

    fun releaseAfterTransfer() {
        ownership.clearPreparation()
        setServiceActive(false, "transfer_finished")
    }

    fun release() {
        ownership.reset()
        clearRoute("release")
        finishJoin(failure("相机 Wi-Fi 连接已取消。", "cancelled"))
    }

    private fun routeLost(network: Network, generation: Long) {
        if (generation != ownership.generation || selected != network) return
        val routeToken = generation
        ownership.reset()
        clearRoute("network_lost")
        onLost(routeToken)
    }

    private fun releaseIfIdle(reason: String) {
        if (!ownership.needed && !isJoining && selected != null) clearRoute(reason)
    }

    private fun bind(network: Network) {
        previousBinding = connectivity.boundNetworkForProcess
        check(connectivity.bindProcessToNetwork(network)) { "Could not bind the camera Wi-Fi route" }
        selected = network
        multicastLock = wifiManager.createMulticastLock("camport:ssdp").apply {
            setReferenceCounted(false)
            acquire()
        }
        val generation = ownership.generation
        val observer = object : ConnectivityManager.NetworkCallback() {
            private fun refresh() {
                scheduleRefresh(network, generation)
            }

            override fun onAvailable(network: Network) = refresh()
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = refresh()
            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) = refresh()
            override fun onLost(network: Network) = refresh()
        }
        monitorCallback = observer
        val monitorRequest = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        connectivity.registerNetworkCallback(monitorRequest, observer)
    }

    @Suppress("UNUSED_PARAMETER")
    private fun clearRoute(reason: String) {
        val releasedToken = ownership.generation
        ownership.nextGeneration()
        ownership.clearPreparation()
        joinDeadline?.let(main::removeCallbacks)
        joinDeadline = null
        joinGeneration = null
        joinCandidate = null
        joinCapabilities = null
        joinLinkProperties = null
        val observer = callback
        callback = null
        if (observer != null) runCatching { connectivity.unregisterNetworkCallback(observer) }
        monitorCallback?.let { runCatching { connectivity.unregisterNetworkCallback(it) } }
        monitorCallback = null
        val lock = multicastLock
        multicastLock = null
        runCatching { if (lock?.isHeld == true) lock.release() }
        var restoreFailed = false
        val pinned = selected
        if (pinned != null) {
            runCatching {
                if (connectivity.boundNetworkForProcess == pinned) {
                    var restored = false
                    for (attempt in 0 until 3) {
                        if (connectivity.bindProcessToNetwork(previousBinding)) {
                            restored = true
                            break
                        }
                    }
                    if (!restored) {
                        restoreFailed = true
                        runCatching { connectivity.bindProcessToNetwork(null) }
                    }
                }
            }.onFailure {
                restoreFailed = true
                runCatching { connectivity.bindProcessToNetwork(null) }
            }
        }
        selected = null
        requestedSsid = null
        requestedHidden = false
        previousBinding = null
        priorWifi = null
        lastRouteSignature = null
        if (restoreFailed) {
            onRouteChanged(
                mapOf(
                    "connected" to false,
                    "restoreFailed" to true,
                    "routeToken" to releasedToken,
                    "reason" to "restore_failed",
                    "message" to "无法恢复原来的手机网络；请在系统设置中重新选择 Wi-Fi。",
                ),
            )
        }
    }

    private fun finishJoin(result: Map<String, Any?>) {
        joinDeadline?.let(main::removeCallbacks)
        joinDeadline = null
        joinGeneration = null
        joinCandidate = null
        joinCapabilities = null
        joinLinkProperties = null
        val completion = joinCompletion
        joinCompletion = null
        completion?.invoke(result)
    }

    private fun failJoin(message: String, reason: String) {
        clearRoute(reason)
        finishJoin(failure(message, reason))
    }

    private fun cameraRequest() = NetworkRequest.Builder()
        .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
        .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)

    private fun scheduleRefresh(network: Network, generation: Long) {
        main.post { refreshRoute(network, generation) }
    }

    private fun scheduleJoinEvaluation(generation: Long) {
        if (generation != ownership.generation || !isJoining || !foreground) return
        main.post { evaluateJoin(generation) }
    }

    private fun evaluateJoin(generation: Long) {
        if (generation != ownership.generation || !isJoining || !foreground) return
        val network = joinCandidate ?: return
        val caps = joinCapabilities ?: return
        val linkProperties = joinLinkProperties ?: return
        if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
            failJoin("收到的网络与相机 Wi-Fi 不匹配，请重试。", "route_mismatch")
            return
        }
        val actual = transportSsid(caps)
        if (actual != null && actual != requestedSsid) {
            failJoin("收到的网络与相机 Wi-Fi 不匹配，请重试。", "route_mismatch")
            return
        }
        if (actual == null &&
            (!requestedHidden ||
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) ||
                linkProperties.linkAddresses.none { it.address is Inet4Address })
        ) {
            failJoin("收到的网络与相机 Wi-Fi 不匹配，请重试。", "route_mismatch")
            return
        }
        try {
            bind(network)
            ownership.prepared()
            finishJoin(rememberRoute(snapshot(network, linkProperties)))
        } catch (_: RuntimeException) {
            failJoin("无法使用相机 Wi-Fi，请检查系统权限或手动连接。", "bind_failed")
        }
    }

    private fun refreshRoute(network: Network, generation: Long) {
        if (generation != ownership.generation || selected != network) return
        val route = description(network)
        val signature = routeSignature(route)
        if (signature == lastRouteSignature) return
        lastRouteSignature = signature
        onRouteChanged(route)
    }

    private fun snapshot(
        network: Network,
        properties: LinkProperties? = null,
    ): Map<String, Any?> = description(network, properties ?: connectivity.getLinkProperties(network))

    private fun rememberRoute(route: Map<String, Any?>): Map<String, Any?> {
        lastRouteSignature = routeSignature(route)
        return route
    }

    @Suppress("DEPRECATION")
    private fun wifiNetworks() = connectivity.allNetworks.filter {
        connectivity.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
    }

    @Suppress("DEPRECATION")
    private fun currentWifi(): Network? = connectivity.activeNetwork?.takeIf {
        connectivity.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
    }

    private fun transportSsid(caps: NetworkCapabilities): String? {
        if (Build.VERSION.SDK_INT < 29) return null
        return (caps.transportInfo as? WifiInfo)?.ssid?.removeSurrounding("\"")
            ?.takeUnless { it.isBlank() || it == WifiManager.UNKNOWN_SSID }
    }

    private fun matchesRoute(
        network: Network,
        expectedHost: String?,
        expectedSsid: String?,
        expectedHidden: Boolean,
    ): Boolean {
        val caps = connectivity.getNetworkCapabilities(network) ?: return false
        if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return false
        val properties = connectivity.getLinkProperties(network) ?: return false
        val ssid = transportSsid(caps) ?: requestedSsid?.takeIf { network == selected }
        return CameraRoutePolicy.matches(
            ssid,
            expectedSsid,
            expectedHidden,
            expectedHost?.let { servesHost(properties, it) },
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
        )
    }

    private fun servesHost(properties: LinkProperties, host: String): Boolean {
        val octets = host.split('.')
        if (octets.size != 4) return false
        val bytes = ByteArray(4) { index ->
            val octet = octets[index].toIntOrNull() ?: return false
            if (octet !in 0..255) return false
            octet.toByte()
        }
        val address = InetAddress.getByAddress(bytes)
        return defaultGateway(properties) == host || properties.routes.any {
            !it.isDefaultRoute && it.destination.contains(address)
        }
    }

    private fun defaultGateway(properties: LinkProperties): String? =
        properties.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress

    private fun description(
        network: Network,
        properties: LinkProperties? = connectivity.getLinkProperties(network),
    ): Map<String, Any?> {
        @Suppress("DEPRECATION")
        val allNetworks = connectivity.allNetworks
        val alternates = allNetworks.filter { candidate ->
            if (candidate == network) return@filter false
            val caps = connectivity.getNetworkCapabilities(candidate) ?: return@filter false
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        }
        val internetAvailable = alternates.isNotEmpty()
        val otherValidatedWifi = alternates.any { candidate ->
            connectivity.getNetworkCapabilities(candidate)
                ?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        }
        val priorWifiRetained = priorWifi?.let { previous ->
            allNetworks.any { it == previous }
        } == true
        val originalWifiRetained = otherValidatedWifi || priorWifiRetained
        val cellularInternet = alternates.any { candidate ->
            connectivity.getNetworkCapabilities(candidate)
                ?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
        }
        val mode = CameraRoutePolicy.internetMode(
            internetAvailable,
            otherValidatedWifi,
            cellularInternet,
        )
        val route = mapOf(
            "connected" to true,
            "host" to properties?.let(::defaultGateway),
            "originalWifiRetained" to originalWifiRetained,
            "internetAvailable" to internetAvailable,
            "fallback" to (mode == "fallback"),
            "localOnlyConcurrency" to localOnlyConcurrencySupported,
            "routeMode" to mode,
            "routeToken" to ownership.generation,
            "message" to when (mode) {
                "parallel" -> "已连接相机，其他应用可继续使用原 Wi-Fi。"
                "cellular" -> "手机当前使用相机网络，其他应用可使用移动网络。"
                "other" -> "手机当前使用相机网络，其他应用可使用其他网络。"
                else -> "正在使用相机网络，暂时无法上网"
            },
        )
        return route
    }

    private fun routeSignature(route: Map<String, Any?>): String = listOf(
        "routeMode",
        "originalWifiRetained",
        "internetAvailable",
        "fallback",
        "host",
        "routeToken",
    ).joinToString("|") { "${route[it]}" }

    private fun failure(message: String, reason: String): Map<String, Any?> =
        mapOf("connected" to false, "message" to message, "reason" to reason)
}
