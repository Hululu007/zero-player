package dev.zeroplayer.zero_player

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object LocalSecretChannels {
    private const val IV_BYTES = 12
    private const val TAG_BITS = 128

    fun installPrelogin(messenger: BinaryMessenger) = install(
        messenger, "zero_player/publication_prelogin", "zero_player.publication_prelogin.v1",
        "无法访问系统保护的预登录配置",
    )

    fun installModelKeys(messenger: BinaryMessenger) = install(
        messenger, "zero_player/model_keys", "zero_player.model_keys.v1",
        "无法访问系统保护的模型密钥",
    )

    private fun install(messenger: BinaryMessenger, channel: String, alias: String, failure: String) {
        val queue = messenger.makeBackgroundTaskQueue()
        MethodChannel(messenger, channel, StandardMethodCodec.INSTANCE, queue)
            .setMethodCallHandler { call, result ->
                val seal = when (call.method) {
                    "seal" -> true
                    "unseal" -> false
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                val data = call.arguments as? ByteArray
                try {
                    require(data != null && data.size in 1..131072)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    val key = loadKey(alias, seal)
                    val output = if (seal) {
                        cipher.init(Cipher.ENCRYPT_MODE, key)
                        require(cipher.iv.size == IV_BYTES)
                        cipher.iv + cipher.doFinal(data)
                    } else {
                        require(data.size >= IV_BYTES + TAG_BITS / 8)
                        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, data, 0, IV_BYTES))
                        cipher.doFinal(data, IV_BYTES, data.size - IV_BYTES)
                    }
                    try {
                        result.success(output)
                    } finally {
                        output.fill(0)
                    }
                } catch (_: Exception) {
                    result.error("unavailable", failure, null)
                } finally {
                    data?.fill(0)
                }
            }
    }

    @Synchronized
    private fun loadKey(alias: String, create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create)
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build())
            generateKey()
        }
    }
}
