package net.yuandev.onexray.vpn

import android.net.InetAddresses
import android.os.Build
import android.os.Process
import android.system.OsConstants
import libXray.TunFlowAdmission
import java.net.InetSocketAddress

internal class AndroidTunUidAdmission(
    allowedUids: Set<Int>,
    private val findOwnerUid: (Int, InetSocketAddress, InetSocketAddress) -> Int,
) : TunFlowAdmission {
    private val admittedUids = buildSet {
        for (uid in allowedUids) {
            add(uid)
            if (!Process.isApplicationUid(uid)) continue
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM ->
                    add(Process.getSdkSandboxUidForAppUid(uid))
                // Android 13 and 14 map an app UID to the corresponding sandbox
                // UID by adding 10000, preserving the Android user's UID range.
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> add(uid + 10_000)
            }
        }
    }

    override fun admit(
        network: String,
        srcIP: String,
        srcPort: Long,
        destIP: String,
        destPort: Long,
    ): Boolean {
        val protocol = when (network) {
            "tcp" -> OsConstants.IPPROTO_TCP
            "udp" -> OsConstants.IPPROTO_UDP
            else -> return false
        }
        if (srcPort !in 1L..65535L || destPort !in 1L..65535L) return false
        return try {
            val local = InetSocketAddress(
                InetAddresses.parseNumericAddress(srcIP),
                srcPort.toInt(),
            )
            val remote = InetSocketAddress(
                InetAddresses.parseNumericAddress(destIP),
                destPort.toInt(),
            )
            val uid = findOwnerUid(protocol, local, remote)
            uid >= 0 && uid in admittedUids
        } catch (_: RuntimeException) {
            // The active VPN can change while a flow is being checked.
            false
        }
    }
}
