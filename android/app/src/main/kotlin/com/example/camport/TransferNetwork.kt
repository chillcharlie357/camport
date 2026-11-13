package com.example.camport

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.net.Inet4Address

/** Process-wide route shared by the UI's PTP session and the foreground service. */
internal class TransferNetwork(context: Context, private val onLost: () -> Unit) {
    private val connectivity = requireNotNull(context.getSystemService(ConnectivityManager::class.java))
    private val wifiManager = requireNotNull(context.applicationContext.getSystemService(WifiManager::class.java))
    private val main = Handler(Looper.getMainLooper())
    private var selected: Network? = null
    private var previousBinding: Network? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var retention: ConnectivityManager.NetworkCallback? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var explicitlyPrepared = false
    private var lost = false
    private var qrSession = false
    private var joinCompletion: ((Map<String, Any?>) -> Unit)? = null
    private var joinDeadline: Runnable? = null

    val isJoining: Boolean get() = joinCompletion != null

    fun joinCameraWifi(
        ssid: String,
        password: String,
        security: String,
        hidden: Boolean,
        completion: (Map<String, Any?>) -> Unit,
    ) {
        Log.i("CameraTransfer", "Wi-Fi join requested security=$security hidden=$hidden")
        if (Build.VERSION.SDK_INT < 29) {
            completion(joinFailure("当前 Android 不支持扫码连接 Wi-Fi；请在系统 Wi-Fi 设置中手动连接相机。"))
            return
        }
        check(!isJoining) { "A camera Wi-Fi connection is already in progress" }
        release()
        qrSession = true
        joinCompletion = completion
        val observer = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                if (callback !== this || !isJoining) return
                try {
                    previousBinding = connectivity.boundNetworkForProcess
                    selected = network
                    check(isWifi(network))
                    check(connectivity.bindProcessToNetwork(network))
                    Log.i("CameraTransfer", "Wi-Fi available and process route bound network=$network")
                    acquireMulticast()
                    explicitlyPrepared = true
                    lost = false
                    finishJoin(description(network))
                } catch (_: RuntimeException) {
                    Log.w("CameraTransfer", "Wi-Fi available but route setup failed")
                    failJoin("无法使用相机 Wi-Fi；请检查系统权限后重试，或在系统 Wi-Fi 设置中手动连接。")
                }
            }

            override fun onUnavailable() {
                if (callback !== this) return
                Log.w("CameraTransfer", "Wi-Fi request unavailable or not approved")
                failJoin("相机 Wi-Fi 连接未获批准或不可用；请确认相机已开启 Wi-Fi 后重试，也可在系统设置中手动连接。")
            }

            override fun onLost(network: Network) {
                if (callback !== this || selected != network) return
                Log.w("CameraTransfer", "Camera Wi-Fi network lost network=$network")
                failJoin("相机 Wi-Fi 已断开；请重新扫码连接，或在系统 Wi-Fi 设置中手动连接。")
                onLost()
            }
        }
        callback = observer
        val deadline = Runnable {
            if (callback === observer && isJoining) {
                failJoin("连接相机 Wi-Fi 超时（45 秒）；请重新扫码连接，或在系统 Wi-Fi 设置中手动连接。")
            }
        }
        joinDeadline = deadline
        main.postDelayed(deadline, 45_000)
        try {
            val specifier = WifiNetworkSpecifier.Builder()
                .setSsid(ssid)
                .setIsHiddenSsid(hidden)
                .apply { if (security == "WPA") setWpa2Passphrase(password) }
                .build()
            val request = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .setNetworkSpecifier(specifier)
                .build()
            connectivity.requestNetwork(request, observer, main, 45_000)
            Log.i("CameraTransfer", "Android Wi-Fi network request submitted")
        } catch (_: RuntimeException) {
            Log.e("CameraTransfer", "Android Wi-Fi network request failed")
            failJoin("无法请求连接相机 Wi-Fi；请检查二维码、Wi-Fi 和系统权限，或在系统设置中手动连接。")
        }
    }

    fun prepare(explicit: Boolean, canReplace: Boolean = true): Map<String, Any?> {
        if (isJoining) return joinFailure("正在连接相机 Wi-Fi；请完成系统确认后等待连接结果。")
        val current = selected
        if (current != null && !lost && isWifi(current)) {
            check(connectivity.bindProcessToNetwork(current)) { "Could not retain the camera Wi-Fi route" }
            acquireMulticast()
            explicitlyPrepared = explicitlyPrepared || explicit
            Log.i("CameraTransfer", "Camera Wi-Fi route retained network=$current")
            return description(current)
        }
        if (qrSession) return joinFailure("二维码指定的相机 Wi-Fi 未连接；请重新扫码，或断开会话后在系统设置中手动连接。")
        check(canReplace) { "Stop the active transfer before changing its Wi-Fi route" }
        // No INTERNET/VALIDATED requirement: a camera DIRECT AP is normally offline.
        val wifi = connectivity.allNetworks.firstOrNull { isWifi(it) }
            ?: return mapOf(
                "connected" to false,
                "message" to "请在系统 Wi-Fi 设置中手动连接相机 DIRECT 网络，再重试。不会使用移动网络传输。",
            )
        release()
        previousBinding = connectivity.boundNetworkForProcess
        selected = wifi
        explicitlyPrepared = explicit
        lost = false
        try {
            check(connectivity.bindProcessToNetwork(wifi)) { "Could not bind to the connected Wi-Fi" }
            acquireMulticast()
            val request = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            val observer = object : ConnectivityManager.NetworkCallback() {
                override fun onLost(network: Network) {
                    main.post {
                        if (callback === this && selected == network && !lost) {
                            lost = true
                            unregister()
                            releaseMulticast()
                            // Keep the dead route pinned until explicit release/retry.
                            // New PTP sockets must fail rather than fall back to cellular.
                            onLost()
                        }
                    }
                }
            }
            callback = observer
            // Observe ALL matching networks so a best-network change cannot hide
            // the loss of the particular network that PTP sockets are pinned to.
            connectivity.registerNetworkCallback(request, observer)
            // Separately retain the already-connected Wi-Fi. No SSID scanning,
            // network specifier, credentials, or app-driven AP connection.
            val keeper = ConnectivityManager.NetworkCallback()
            retention = keeper
            connectivity.requestNetwork(request, keeper)
            check(isWifi(wifi)) { "Camera Wi-Fi disconnected while preparing its route" }
            Log.i("CameraTransfer", "Current Wi-Fi route bound network=$wifi explicit=$explicit")
            return description(wifi)
        } catch (error: RuntimeException) {
            release()
            throw error
        }
    }

    fun releaseAfterTransfer() {
        // An explicitly prepared PTP session belongs to the caller until disconnect.
        if (!explicitlyPrepared && !lost) {
            Log.i("CameraTransfer", "Releasing temporary Wi-Fi route after transfer")
            release()
        } else {
            Log.i("CameraTransfer", "Keeping explicitly selected camera Wi-Fi route")
        }
    }

    fun release() {
        Log.i("CameraTransfer", "Releasing selected Wi-Fi route network=${selected ?: "none"}")
        val completion = joinCompletion
        joinCompletion = null
        joinDeadline?.let(main::removeCallbacks)
        joinDeadline = null
        unregister()
        releaseMulticast()
        val pinned = selected
        try {
            if (pinned != null && connectivity.boundNetworkForProcess == pinned) {
                if (!connectivity.bindProcessToNetwork(previousBinding)) {
                    check(connectivity.bindProcessToNetwork(null)) { "Could not release the camera Wi-Fi route" }
                }
            }
        } finally {
            selected = null
            previousBinding = null
            explicitlyPrepared = false
            lost = false
            qrSession = false
            Log.i("CameraTransfer", "Wi-Fi route released")
            completion?.invoke(joinFailure("相机 Wi-Fi 连接已取消；需要时请重新扫码连接。"))
        }
    }

    private fun finishJoin(description: Map<String, Any?>) {
        joinDeadline?.let(main::removeCallbacks)
        joinDeadline = null
        val completion = joinCompletion
        joinCompletion = null
        Log.i("CameraTransfer", "Wi-Fi join complete gateway=${description["host"] ?: "unknown"}")
        completion?.invoke(description)
    }

    private fun failJoin(message: String) {
        Log.w("CameraTransfer", "Wi-Fi join failed: $message")
        val completion = joinCompletion
        joinCompletion = null
        runCatching { release() }
        completion?.invoke(joinFailure(message))
    }

    private fun joinFailure(message: String): Map<String, Any?> =
        mapOf("connected" to false, "message" to message, "host" to null)

    private fun unregister() {
        val observers = listOfNotNull(callback, retention)
        callback = null
        retention = null
        // Also safe when requestNetwork threw before the registration completed.
        observers.forEach { observer -> runCatching { connectivity.unregisterNetworkCallback(observer) } }
    }

    private fun acquireMulticast() {
        if (multicastLock?.isHeld == true) return
        // SSDP 239.255.255.250:1900 responses may otherwise be filtered by Wi-Fi.
        // Owned by the connected session, never a permanent Application lock.
        val lock = wifiManager.createMulticastLock("camport:ssdp")
        multicastLock = lock
        lock.setReferenceCounted(false)
        lock.acquire()
    }

    private fun releaseMulticast() {
        val lock = multicastLock
        multicastLock = null
        runCatching { if (lock?.isHeld == true) lock.release() }
            .onFailure { Log.w("CameraTransfer", "Could not release multicast lock", it) }
    }

    private fun isWifi(network: Network): Boolean =
        connectivity.getNetworkCapabilities(network)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true

    private fun description(network: Network): Map<String, Any?> {
        val gateway = connectivity.getLinkProperties(network)?.routes
            ?.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }
            ?.gateway?.hostAddress
        return mapOf(
            "connected" to true,
            "message" to if (qrSession) "已连接二维码指定的相机 Wi-Fi。" else "已绑定当前 Wi-Fi；请确认这是相机的 DIRECT 网络。",
            "host" to gateway,
        )
    }
}
