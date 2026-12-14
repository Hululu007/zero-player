package dev.zeroplayer.zero_player

import io.flutter.plugin.common.BinaryMessenger

internal object PublicationPreloginCipher {
    fun install(messenger: BinaryMessenger) = LocalSecretChannels.installPrelogin(messenger)
}
