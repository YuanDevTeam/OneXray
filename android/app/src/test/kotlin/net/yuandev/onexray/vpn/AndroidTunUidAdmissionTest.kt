package net.yuandev.onexray.vpn

import android.app.Application
import android.os.Build
import android.os.Process
import android.system.OsConstants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.net.InetSocketAddress

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [29, 34, 35], application = Application::class)
class AndroidTunUidAdmissionTest {
    private val selectedUid = 110_123

    @Test fun looksUpTheExactIpv4AndIpv6Tuples() {
        val requests = mutableListOf<Triple<Int, InetSocketAddress, InetSocketAddress>>()
        val admission = AndroidTunUidAdmission(setOf(selectedUid)) { protocol, local, remote ->
            requests.add(Triple(protocol, local, remote))
            selectedUid
        }
        assertTrue(admission.admit("tcp", "198.18.0.1", 49152, "192.0.2.1", 443))
        assertTrue(admission.admit("udp", "fd00::1", 49153, "2001:db8::2", 53))
        assertEquals(listOf(
            Triple(OsConstants.IPPROTO_TCP, InetSocketAddress("198.18.0.1", 49152),
                InetSocketAddress("192.0.2.1", 443)),
            Triple(OsConstants.IPPROTO_UDP, InetSocketAddress("fd00::1", 49153),
                InetSocketAddress("2001:db8::2", 53)),
        ), requests)
    }

    @Test fun rejectsOtherUsersAndUnresolvedOwnersEvenForDns() {
        for (uid in listOf(Process.INVALID_UID, 1051, 10_123, 110_124)) {
            val admission = AndroidTunUidAdmission(setOf(selectedUid)) { _, _, _ -> uid }
            assertFalse(admission.admit("udp", "198.18.0.1", 49152, "192.0.2.53", 53))
        }
        val inactiveVpn = AndroidTunUidAdmission(setOf(selectedUid)) { _, _, _ ->
            throw SecurityException("VPN no longer active")
        }
        assertFalse(inactiveVpn.admit("tcp", "198.18.0.1", 49152, "192.0.2.1", 443))
    }

    @Test fun recognizesOnlyTheSelectedUsersSdkSandboxOnAndroid13AndLater() {
        val ownsFlow = { uid: Int ->
            val admission = AndroidTunUidAdmission(setOf(selectedUid)) { _, _, _ -> uid }
            admission.admit("tcp", "198.18.0.1", 49152, "192.0.2.1", 443)
        }
        assertEquals(Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU, ownsFlow(120_123))
        assertFalse(ownsFlow(20_123))
        assertFalse(ownsFlow(120_124))
    }

    @Test fun rejectsInvalidInputsBeforeOwnerLookup() {
        val admission = AndroidTunUidAdmission(setOf(selectedUid)) { _, _, _ ->
            throw AssertionError("Invalid tuple reached the owner lookup")
        }
        assertFalse(admission.admit("icmp", "198.18.0.1", 49152, "192.0.2.1", 443))
        assertFalse(admission.admit("udp", "198.18.0.1", 49152, "[fd00::invalid]", 53))
        assertFalse(admission.admit("udp", "198.18.0.1", 0, "192.0.2.1", 53))
        assertFalse(admission.admit("udp", "198.18.0.1", 49152, "192.0.2.1", 65536))
    }
}
