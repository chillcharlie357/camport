package com.example.camport

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.system.Os
import android.util.Base64
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileOutputStream
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class CameraCredentialBridge(private val context: Context) : MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null

    fun attach(engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger
        channel = MethodChannel(
            messenger, "camport/camera_credentials", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).also { it.setMethodCallHandler(this) }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    @Synchronized
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            val id = requireNotNull(call.argument<String>("profileId")).toByteArray()
            require(id.isNotEmpty())
            val digest = MessageDigest.getInstance("SHA-256").digest(id)
            val name = Base64.encodeToString(digest, Base64.URL_SAFE or Base64.NO_WRAP)
            val file = File(context.noBackupFilesDir, "camera-v1-$name")
            val pending = File(file.path + ".part")
            when (call.method) {
                "saveSecret" -> {
                    val secret = requireNotNull(call.argument<String>("secret"))
                    val cipher = Cipher.getInstance(TRANSFORMATION)
                    cipher.init(Cipher.ENCRYPT_MODE, key(create = true))
                    cipher.updateAAD(id)
                    val ciphertext = cipher.doFinal(secret.toByteArray())
                    check(cipher.iv.size == IV_BYTES)
                    try {
                        FileOutputStream(pending).use { output ->
                            output.write(cipher.iv)
                            output.write(ciphertext)
                            output.fd.sync()
                        }
                        Os.rename(pending.path, file.path)
                    } finally {
                        pending.delete()
                    }
                    result.success(null)
                }
                "readSecret" -> {
                    if (!file.exists()) return result.success(null)
                    val bytes = file.readBytes()
                    val cipher = Cipher.getInstance(TRANSFORMATION)
                    cipher.init(Cipher.DECRYPT_MODE, key(create = false), GCMParameterSpec(128, bytes, 0, IV_BYTES))
                    cipher.updateAAD(id)
                    val secret = cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES)
                    result.success(secret.toString(Charsets.UTF_8))
                }
                "deleteSecret" -> {
                    check(!pending.exists() || pending.delete())
                    check(!file.exists() || file.delete())
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("credential_store", "无法访问相机凭证库", null)
        }
    }

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        check(create)
        val spec = KeyGenParameterSpec.Builder(
            ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).run {
            init(spec)
            generateKey()
        }
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val ALIAS = "camport.camera-wifi.v1"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
    }
}
