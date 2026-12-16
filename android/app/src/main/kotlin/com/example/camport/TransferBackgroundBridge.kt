package com.example.camport

import android.Manifest
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.widget.Toast
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/** Lives with the Application/engine, never with an Activity or a second queue. */
class TransferBackgroundBridge(private val app: CameraTransferApplication) : MethodChannel.MethodCallHandler {
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var activity = WeakReference<MainActivity>(null)
    private var resumed = false
    private var visible = false
    private var closingTask = false
    private var pendingStart: MethodChannel.Result? = null
    private var startToken = 0L
    private var permissionInFlight = false
    private var pendingNetworkPrepare: MethodChannel.Result? = null
    private var localPermissionRequest: Pair<Int, String>? = null
    private var pendingJoin: MethodChannel.Result? = null
    private var pendingJoinArgs: JoinArgs? = null
    private var joinPermissionRequest: Pair<Int, List<String>>? = null
    private var nextLocalPermissionRequestCode = 5_000
    private var pageRouteRequested = false
    private var lastPrepareHost: String? = null
    private var lastPrepareSsid: String? = null
    private var lastPrepareHidden: Boolean = false

    private class JoinArgs(
        val ssid: String,
        val password: String,
        val security: String,
        val hidden: Boolean,
    )
    internal var service: CameraTransferService? = null
        private set
    private val network = TransferNetwork(app, { route ->
        channel?.invokeMethod("networkStatus", route)
    }) { token ->
        pageRouteRequested = false
        lastPrepareHost = null
        lastPrepareSsid = null
        lastPrepareHidden = false
        channel?.invokeMethod("event", mapOf("event" to "networkLost", "routeToken" to token))
        failStart("network_lost", "Camera Wi-Fi was lost; reconnect before resuming")
        stopRuntime()
    }
    private val startDeadline = Runnable {
        failStart("foreground_start_timeout", "Android did not confirm foreground protection")
        stopRuntime()
    }

    val hasActivity: Boolean get() = activity.get() != null

    fun attachEngine(engine: FlutterEngine) {
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    fun detachEngine() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    fun attachActivity(value: MainActivity) {
        activity = WeakReference(value)
        closingTask = false
    }

    fun activityResumed(value: MainActivity, valueResumed: Boolean) {
        if (activity.get() !== value) return
        resumed = valueResumed
        if (valueResumed) {
            visible = true
            network.resumeForeground()
            if (pageRouteRequested && localNetworkPermissionFailure() == null &&
                network.setCameraRouteActive(
                    true,
                    lastPrepareHost,
                    lastPrepareSsid,
                    lastPrepareHidden,
                )?.get("connected") == false) {
                failStart("camera_route_unavailable", "Camera route is unavailable; reconnect before resuming")
            }
        }
    }

    fun activityStopped(value: MainActivity) {
        if (activity.get() !== value) return
        resumed = false
        visible = false
        if (pendingJoin != null || joinPermissionRequest != null ||
            pendingNetworkPrepare != null || localPermissionRequest != null) {
            return
        }
        network.suspendForeground()
    }

    fun detachActivity(value: MainActivity, finishing: Boolean) {
        if (activity.get() !== value) return
        activity.clear()
        resumed = false
        visible = false
        if (finishing) taskRemoved()
        else if (closingTask) scheduleClosedEngineCleanup()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "start" -> {
                    val count = number(call, "pendingFiles")
                    require(count in 1L..Int.MAX_VALUE.toLong()) { "pendingFiles must be a positive integer" }
                    beginStart(count.toInt(), result)
                }
                "update" -> {
                    val filename = call.argument<String>("filename")
                    require(!filename.isNullOrBlank()) { "filename is required" }
                    val bytes = number(call, "bytes")
                    val total = call.argument<Number>("total")?.toLong()
                    require(bytes >= 0 && (total == null || total >= 0)) { "Byte counts cannot be negative" }
                    val running = service ?: throw IllegalStateException("No active foreground transfer")
                    running.updateProgress(filename, bytes, total)
                    result.success(null)
                }
                "stop" -> {
                    cancelNetworkPreparation("网络准备已取消；需要时请重新连接相机。")
                    failStart("transfer_stopped", "Transfer protection was stopped before start completed")
                    stopRuntime()
                    result.success(null)
                }
                "prepareNetwork" -> {
                    lastPrepareHost = call.argument<String>("expectedHost")
                    lastPrepareSsid = call.argument<String>("expectedSsid")
                    lastPrepareHidden = call.argument<Boolean>("expectedHidden") ?: false
                    prepareNetwork(result)
                }
                "localOnlyConcurrencySupported" -> result.success(network.localOnlyConcurrencySupported)
                "setCameraRouteActive" -> {
                    val active = call.argument<Boolean>("active")
                        ?: throw IllegalArgumentException("active is required")
                    pageRouteRequested = active
                    val description = if (!active) {
                        network.setCameraRouteActive(false)
                        null
                    } else if (visible && localNetworkPermissionFailure() == null) {
                        val expectedHost =
                            call.argument<String>("expectedHost") ?: lastPrepareHost
                        val expectedSsid =
                            call.argument<String>("expectedSsid") ?: lastPrepareSsid
                        val expectedHidden =
                            call.argument<Boolean>("expectedHidden") ?: lastPrepareHidden
                        network.setCameraRouteActive(
                            true,
                            expectedHost,
                            expectedSsid,
                            expectedHidden,
                        )
                    } else {
                        null
                    }
                    result.success(description)
                }
                "releaseNetwork" -> {
                    check(service == null && pendingStart == null) { "Stop the active transfer before releasing Wi-Fi" }
                    cancelNetworkPreparation("已取消网络准备并断开相机会话。")
                    cancelJoin("已取消连接相机 Wi-Fi 并断开相机会话。")
                    pageRouteRequested = false
                    lastPrepareHost = null
                    lastPrepareSsid = null
                    lastPrepareHidden = false
                    network.release()
                    result.success(null)
                }
                "joinCameraWifi" -> try {
                    joinCameraWifi(call, result)
                } catch (_: RuntimeException) {
                    result.error("wifi_join_failed", "无法连接相机 Wi-Fi，请重新扫码。", null)
                }
                "openWifiSettings" -> {
                    val host = activity.get()
                    check(host != null && resumed) { "Open Wi-Fi settings while the app is visible" }
                    try {
                        host.startActivity(Intent(if (Build.VERSION.SDK_INT >= 29) Settings.Panel.ACTION_WIFI else Settings.ACTION_WIFI_SETTINGS))
                    } catch (_: ActivityNotFoundException) {
                        host.startActivity(Intent(Settings.ACTION_WIFI_SETTINGS))
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: IllegalArgumentException) {
            result.error("invalid_arguments", error.message, null)
        } catch (error: IllegalStateException) {
            result.error("transfer_state", error.message, null)
        } catch (error: RuntimeException) {
            result.error("transfer_platform_error", error.message, error.javaClass.simpleName)
        }
    }

    private fun number(call: MethodCall, key: String): Long =
        (call.argument<Number>(key) ?: throw IllegalArgumentException("$key is required")).toLong()

    private fun requiredLocalNetworkPermission(): String? {
        // https://developer.android.com/privacy-and-security/local-network-permission
        val deviceSdk = Build.VERSION.SDK_INT
        val targetSdk = app.applicationInfo.targetSdkVersion
        return when {
            deviceSdk >= 37 && targetSdk >= 37 -> ACCESS_LOCAL_NETWORK
            // Android 16 opt-in uses NEARBY_WIFI_DEVICES. Its compatibility
            // change query is a hidden SystemApi, so do not reflect into it.
            // Ask at the explicit prepare action on Android 16, making both
            // stock and RESTRICT_LOCAL_NETWORK-enabled test devices safe.
            deviceSdk == 36 -> Manifest.permission.NEARBY_WIFI_DEVICES
            // Android 17 with target <= 36 receives the INTERNET split grant.
            // Android <= 15 has no LAN runtime permission for these raw sockets.
            else -> null
        }
    }

    @Suppress("DEPRECATION")
    private fun localNetworkPermissionFailure(): Map<String, Any?>? {
        val permission = requiredLocalNetworkPermission() ?: return null
        val declared = app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_PERMISSIONS)
            .requestedPermissions?.contains(permission) == true
        if (!declared) {
            return localNetworkDenied(
                permission, "missingDeclaration",
                "当前 Android 构建缺少 $permission 声明；请更新应用，不能将此状态当作相机掉线。",
            )
        }
        if (app.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) return null
        return localNetworkDenied(
            permission, "permissionRequired",
            "连接相机需要允许本地网络/附近设备权限（$permission）；请在应用前台授权，或到系统应用权限设置中允许。相机 Wi-Fi 不会因此自动连接。",
        )
    }

    private fun localNetworkDenied(permission: String?, status: String, message: String): Map<String, Any?> = mapOf(
        "connected" to false,
        "message" to message,
        "permission" to permission,
        "permissionStatus" to status,
    )

    private fun prepareNetwork(result: MethodChannel.Result) {
        val failure = localNetworkPermissionFailure()
        if (failure == null) {
            completeNetworkPreparation(result)
            return
        }
        if (failure["permissionStatus"] == "missingDeclaration") {
            result.success(failure)
            return
        }
        val permission = requiredLocalNetworkPermission() ?: return
        if (pendingNetworkPrepare != null || localPermissionRequest != null || permissionInFlight) {
            result.success(localNetworkDenied(permission, "requestInProgress", "权限申请正在进行；请完成系统提示后重试连接。"))
            return
        }
        val host = activity.get()
        if (host == null || !resumed || host.isFinishing || host.isDestroyed || closingTask) {
            result.success(localNetworkDenied(
                permission, "foregroundRequired",
                "尚未授予本地网络/附近设备权限（$permission）；请打开应用并重新连接相机，后台无法弹出权限申请。",
            ))
            return
        }
        // Keep only the MethodChannel Result and request identity on this bridge;
        // permission delivery survives Activity recreation without retaining it.
        val code = nextLocalPermissionRequestCode
        nextLocalPermissionRequestCode = if (code >= 65_535) 5_000 else code + 1
        pendingNetworkPrepare = result
        localPermissionRequest = code to permission
        try {
            host.requestPermissions(arrayOf(permission), code)
        } catch (_: RuntimeException) {
            pendingNetworkPrepare = null
            localPermissionRequest = null
            result.success(localNetworkDenied(permission, "requestUnavailable", "无法申请本地网络权限；请返回应用前台，或在系统应用权限设置中允许附近设备/本地网络后重试。"))
        }
    }

    private fun completeNetworkPreparation(result: MethodChannel.Result) {
        try {
            // Recheck after a system prompt: never bind or acquire a multicast
            // lock after a denial/revocation, and never turn it into networkLost.
            val failure = localNetworkPermissionFailure()
            if (failure != null) {
                result.success(failure)
            } else if (!visible && service == null && pendingStart == null) {
                result.success(joinDenied(null, "foregroundRequired", "请回到前台继续连接相机。"))
            } else {
                val route = network.prepare(
                    explicit = true,
                    canReplace = service == null && pendingStart == null,
                    expectedHost = lastPrepareHost,
                    expectedSsid = lastPrepareSsid,
                    expectedHidden = lastPrepareHidden,
                )
                if (route["connected"] == true) {
                    if (lastPrepareHost == null) lastPrepareHost = route["host"] as? String
                }
                result.success(route)
            }
        } catch (_: SecurityException) {
            result.success(localNetworkDenied(
                requiredLocalNetworkPermission(), "permissionDenied",
                "系统拒绝了本地网络访问权限；请在应用权限设置中允许附近设备/本地网络后重试，这不表示相机掉线。",
            ))
        } catch (error: RuntimeException) {
            result.error("network_prepare_failed", error.message, error.javaClass.simpleName)
        }
    }

    private fun joinCameraWifi(call: MethodCall, result: MethodChannel.Result) {
        val ssid = call.argument<String>("ssid")?.trim()
        require(!ssid.isNullOrBlank()) { "ssid is required" }
        val password = call.argument<String>("password") ?: ""
        val security = call.argument<String>("security") ?: "nopass"
        require(security == "WPA" || security == "WEP" || security == "nopass") {
            "security must be 'WPA', 'WEP' or 'nopass'"
        }
        require(security != "WPA" || password.isNotBlank()) { "password is required for WPA" }
        val hidden = call.argument<Boolean>("hidden") ?: false
        if (Build.VERSION.SDK_INT < 29) {
            result.success(joinDenied(
                null, "unsupported",
                "当前 Android 版本不支持扫码连接 Wi-Fi；请在系统 Wi-Fi 设置中手动连接相机。",
            ))
            return
        }
        if (service != null || pendingStart != null) {
            result.error("transfer_active", "请先暂停或停止当前传输，再连接相机 Wi-Fi。", null)
            return
        }
        val host = activity.get()
        if (host == null || !resumed || host.isFinishing || host.isDestroyed || closingTask) {
            result.success(joinDenied(null, "foregroundRequired", "扫码连接 Wi-Fi 需要在应用前台进行；请打开应用后重试。"))
            return
        }
        if (pendingJoin != null || joinPermissionRequest != null || network.isJoining ||
            permissionInFlight || pendingNetworkPrepare != null
        ) {
            result.success(joinDenied(null, "requestInProgress", "已有连接或权限操作正在进行；请完成系统提示或等待连接结果。"))
            return
        }
        val required = joinRequiredPermissions()
        val undeclared = required.filterNot { declared(it) }
        if (undeclared.isNotEmpty()) {
            result.success(joinDenied(
                undeclared.joinToString(","), "missingDeclaration",
                "当前 Android 构建缺少连接 Wi-Fi 所需权限声明（${undeclared.joinToString(", ")}）；请更新应用后重试。",
            ))
            return
        }
        val ungranted = required.filterNot { app.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
        if (ungranted.isNotEmpty()) {
            requestJoinPermission(JoinArgs(ssid, password, security, hidden), ungranted, result)
            return
        }
        if (Build.VERSION.SDK_INT in 29..32 && !locationEnabled()) {
            result.success(joinDenied(null, "locationDisabled", "连接相机 Wi-Fi 需要开启系统定位服务；请在系统设置中开启定位后重试。"))
            return
        }
        startJoin(JoinArgs(ssid, password, security, hidden), result)
    }

    private fun joinRequiredPermissions(): List<String> {
        val sdk = Build.VERSION.SDK_INT
        val target = app.applicationInfo.targetSdkVersion
        val permissions = mutableListOf<String>()
        when {
            sdk >= 33 -> permissions.add(Manifest.permission.NEARBY_WIFI_DEVICES)
            sdk in 29..32 -> permissions.add(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        if (sdk >= 37 && target >= 37) permissions.add(ACCESS_LOCAL_NETWORK)
        return permissions.distinct()
    }

    private fun startJoin(args: JoinArgs, result: MethodChannel.Result) {
        lastPrepareHost = null
        lastPrepareSsid = args.ssid
        lastPrepareHidden = args.hidden
        pendingJoin = result
        pendingJoinArgs = args
        network.joinCameraWifi(args.ssid, args.password, args.security, args.hidden) { description ->
            val pending = pendingJoin
            pendingJoin = null
            pendingJoinArgs = null
            if (description["connected"] == true) {
                lastPrepareHost = description["host"] as? String
                lastPrepareSsid = args.ssid
                lastPrepareHidden = args.hidden
            } else {
                lastPrepareHost = null
                lastPrepareSsid = null
                lastPrepareHidden = false
            }
            pending?.success(description)
        }
    }

    private fun requestJoinPermission(args: JoinArgs, permissions: List<String>, result: MethodChannel.Result) {
        val code = nextLocalPermissionRequestCode
        nextLocalPermissionRequestCode = if (code >= 65_535) 5_000 else code + 1
        pendingJoin = result
        pendingJoinArgs = args
        joinPermissionRequest = code to permissions
        try {
            activity.get()!!.requestPermissions(permissions.toTypedArray(), code)
        } catch (_: RuntimeException) {
            pendingJoin = null
            pendingJoinArgs = null
            joinPermissionRequest = null
            result.success(joinDenied(null, "requestUnavailable", "无法申请连接 Wi-Fi 所需权限；请在应用权限设置中允许后重试。"))
        }
    }

    private fun cancelJoin(message: String) {
        val result = pendingJoin ?: return
        pendingJoin = null
        pendingJoinArgs = null
        joinPermissionRequest = null
        result.success(joinDenied(null, "cancelled", message))
    }

    @Suppress("DEPRECATION")
    private fun locationEnabled(): Boolean {
        val manager = app.getSystemService(LocationManager::class.java) ?: return false
        return try {
            manager.isLocationEnabled
        } catch (_: RuntimeException) {
            false
        }
    }

    private fun declared(permission: String): Boolean =
        app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_PERMISSIONS)
            .requestedPermissions?.contains(permission) == true

    private fun joinDenied(permission: String?, status: String, message: String): Map<String, Any?> = mapOf(
        "connected" to false,
        "message" to message,
        "permission" to permission,
        "permissionStatus" to status,
        "host" to null,
    )

    private fun cancelNetworkPreparation(message: String) {
        val result = pendingNetworkPrepare ?: return
        pendingNetworkPrepare = null
        // Keep the in-flight request identity until its callback, so another
        // prepare cannot stack a dialog or bind after this operation was canceled.
        result.success(localNetworkDenied(localPermissionRequest?.second, "cancelled", message))
    }

    private fun beginStart(count: Int, result: MethodChannel.Result) {
        val permissionFailure = localNetworkPermissionFailure()
        if (permissionFailure != null) {
            // start/background resume cannot request LAN permission or bypass a
            // denied prepareNetwork by binding directly through the service path.
            result.error("local_network_permission_required", permissionFailure["message"].toString(), permissionFailure)
            return
        }
        if (pendingStart != null) {
            result.error("start_in_progress", "Foreground protection is already starting", null)
            return
        }
        service?.let {
            it.pendingFiles = count
            result.success(notificationState())
            return
        }
        check(activity.get() != null && resumed && !closingTask) {
            "Start camera transfer while the app is visible, before returning to the background"
        }
        val route = try {
            network.prepare(
                explicit = true,
                canReplace = service == null && pendingStart == null,
                expectedHost = lastPrepareHost,
                expectedSsid = lastPrepareSsid,
                expectedHidden = lastPrepareHidden,
            )
        } catch (error: RuntimeException) {
            network.releaseAfterTransfer()
            throw error
        }
        if (route["connected"] != true) {
            network.releaseAfterTransfer()
            throw IllegalStateException(route["message"].toString())
        }
        try {
            network.setServiceActive(true)
        } catch (error: RuntimeException) {
            network.releaseAfterTransfer()
            throw error
        }
        if (route["host"] is String) lastPrepareHost = route["host"] as String
        pendingStart = result
        val token = ++startToken
        main.postDelayed(startDeadline, 15_000)
        try {
            val intent = Intent(app, CameraTransferService::class.java)
                .setAction(CameraTransferService.ACTION_START)
                .putExtra("token", token)
                .putExtra("pendingFiles", count)
            if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(intent) else app.startService(intent)
        } catch (error: RuntimeException) {
            failStart("foreground_start_failed", error.message ?: "Android refused the foreground service")
            stopRuntime()
        }
    }

    internal fun acceptsStart(token: Long): Boolean = pendingStart != null && startToken == token

    internal fun serviceStarted(value: CameraTransferService, token: Long) {
        if (!acceptsStart(token)) {
            value.finishTransfer()
            return
        }
        service = value
        network.setServiceActive(true, "service_started")
        main.removeCallbacks(startDeadline)
        val host = activity.get()
        if (Build.VERSION.SDK_INT >= 33 &&
            app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
            host != null && resumed && !permissionInFlight
        ) {
            // Request only for this explicit user-started transfer, never on launch.
            // The Result stays on this process bridge across Activity recreation.
            permissionInFlight = true
            try {
                host.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_REQUEST)
                return
            } catch (_: RuntimeException) {
                permissionInFlight = false
            }
        }
        completeStart()
    }

    fun onPermissionResult(requestCode: Int) {
        val joinRequest = joinPermissionRequest
        if (joinRequest != null && requestCode == joinRequest.first) {
            joinPermissionRequest = null
            val result = pendingJoin ?: return
            val args = pendingJoinArgs ?: return
            pendingJoin = null
            pendingJoinArgs = null
            val stillMissing = joinRequest.second.filterNot {
                app.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
            }
            if (stillMissing.isNotEmpty()) {
                result.success(joinDenied(
                    stillMissing.joinToString(","), "permissionDenied",
                    "连接相机 Wi-Fi 所需权限未获允许（${stillMissing.joinToString(", ")}）；请在系统应用设置中允许后重试。应用未自动连接相机或切换 Wi-Fi。",
                ))
            } else if (Build.VERSION.SDK_INT in 29..32 && !locationEnabled()) {
                result.success(joinDenied(null, "locationDisabled", "连接相机 Wi-Fi 需要开启系统定位服务；请在系统设置中开启定位后重试。"))
            } else {
                startJoin(args, result)
            }
            return
        }
        val localRequest = localPermissionRequest
        if (localRequest != null && requestCode == localRequest.first) {
            localPermissionRequest = null
            val result = pendingNetworkPrepare ?: return
            pendingNetworkPrepare = null
            if (app.checkSelfPermission(localRequest.second) != PackageManager.PERMISSION_GRANTED) {
                result.success(localNetworkDenied(
                    localRequest.second, "permissionDenied",
                    "本地网络/附近设备权限未获允许（${localRequest.second}）；请在系统应用权限设置中允许后重试。应用未自动连接相机或切换 Wi-Fi。",
                ))
            } else {
                // This completes the caller's explicit prepare only: bind the
                // already-connected Wi-Fi, never join an AP or start discovery/PTP.
                completeNetworkPreparation(result)
            }
            return
        }
        if (requestCode != NOTIFICATION_REQUEST) return
        permissionInFlight = false
        if (service != null) {
            val state = notificationState()
            if (state["notificationsEnabled"] == false) {
                Toast.makeText(app, state["message"].toString(), Toast.LENGTH_LONG).show()
            }
            completeStart()
        }
    }

    private fun completeStart() {
        val result = pendingStart ?: return
        pendingStart = null
        result.success(notificationState())
    }

    private fun notificationState(): Map<String, Any> {
        val manager = requireNotNull(app.getSystemService(NotificationManager::class.java))
        val denied = Build.VERSION.SDK_INT >= 33 &&
            app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        val channelBlocked = Build.VERSION.SDK_INT >= 26 &&
            manager.getNotificationChannel(CameraTransferService.NOTIFICATION_CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE
        val state = when {
            denied -> "permissionDenied"
            !manager.areNotificationsEnabled() -> "appBlocked"
            channelBlocked -> "channelBlocked"
            else -> "enabled"
        }
        return mapOf(
            "notificationsEnabled" to (state == "enabled"),
            "notificationStatus" to state,
            "message" to when (state) {
                "permissionDenied" -> "前台传输服务已运行；通知权限被拒绝，仅可在系统活动应用中查看和停止。"
                "appBlocked", "channelBlocked" -> "前台传输服务已运行；系统已关闭传输通知，请在系统设置中开启。"
                else -> "前台传输服务已运行，持续通知已开启。"
            },
        )
    }

    internal fun serviceFailed(value: CameraTransferService, error: RuntimeException) {
        val starting = pendingStart != null
        failStart("foreground_start_failed", error.message ?: "Could not protect the camera transfer")
        if (!starting) emit("budgetExpired")
        value.finishTransfer()
        network.releaseAfterTransfer()
    }

    internal fun serviceStopped(value: CameraTransferService) {
        if (service === value) {
            service = null
            network.releaseAfterTransfer()
        }
    }

    internal fun serviceDestroyed(value: CameraTransferService) {
        if (service === value) {
            service = null
            emit("budgetExpired")
            failStart("service_destroyed", "Android stopped foreground protection")
            network.releaseAfterTransfer()
        }
    }

    internal fun interrupt(event: String) {
        emit(event)
        failStart("transfer_interrupted", "Transfer interrupted: $event")
        stopRuntime()
    }

    internal fun engineStopping() {
        cancelNetworkPreparation("Dart 引擎已停止；下次打开应用后可重新申请本地网络权限。")
        cancelJoin("Dart 引擎已停止；相机 Wi-Fi 连接已取消，下次打开应用后可重新扫码。")
        localPermissionRequest = null
        joinPermissionRequest = null
        pageRouteRequested = false
        lastPrepareHost = null
        lastPrepareSsid = null
        lastPrepareHidden = false
        failStart("engine_stopped", "The Dart engine stopped; resume the persisted queue on next launch")
        try {
            stopRuntime()
        } finally {
            network.release()
        }
    }

    internal fun taskRemoved() {
        closingTask = true
        cancelNetworkPreparation("应用已关闭，未继续准备网络；请重新打开应用后连接相机。")
        cancelJoin("应用已关闭，相机 Wi-Fi 连接已取消；请重新打开应用后连接相机。")
        localPermissionRequest = null
        joinPermissionRequest = null
        permissionInFlight = false
        pageRouteRequested = false
        lastPrepareHost = null
        lastPrepareSsid = null
        lastPrepareHidden = false
        if (service != null || pendingStart != null) emit("pauseRequested")
        failStart("task_closed", "The application task was closed")
        try {
            stopRuntime()
        } finally {
            try {
                network.release()
            } finally {
                // Give Dart's pause/persist callback a turn, then destroy the idle engine.
                // Activity detach happens first; opening a new Activity cancels this path.
                scheduleClosedEngineCleanup()
            }
        }
    }

    private fun emit(event: String) {
        channel?.invokeMethod("event", event)
    }

    private fun scheduleClosedEngineCleanup() {
        main.postDelayed({ if (closingTask && !hasActivity) app.destroyClosedTaskEngine() }, 1_000)
    }

    private fun failStart(code: String, message: String) {
        main.removeCallbacks(startDeadline)
        val result = pendingStart
        pendingStart = null
        result?.error(code, message, null)
    }

    private fun stopRuntime() {
        try {
            service?.finishTransfer()
        } finally {
            try {
                app.stopService(Intent(app, CameraTransferService::class.java))
            } finally {
                network.releaseAfterTransfer()
            }
        }
    }

    companion object {
        const val CHANNEL = "camport/transfer_background"
        private const val NOTIFICATION_REQUEST = 4317
        // String keeps compileSdk 36 compatible; do not request on target < 37.
        private const val ACCESS_LOCAL_NETWORK = "android.permission.ACCESS_LOCAL_NETWORK"
    }
}
