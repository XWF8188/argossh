package com.weibreeze.argossh

import com.jcraft.jsch.HostKeyRepository
import com.weibreeze.argossh.core.ServerProfile
import com.weibreeze.argossh.data.ArgoStore
import com.weibreeze.argossh.ssh.HostKeyDecisionHandler
import com.weibreeze.argossh.ssh.PromptingHostKeyRepository
import com.weibreeze.argossh.ssh.SshFailure
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class SshHostKeyRepositoryTest {
    private fun repository(
        known: ArgoStore.KnownHostKey? = null,
        approve: Boolean = true,
        saved: MutableList<Pair<String, String>> = mutableListOf()
    ) = PromptingHostKeyRepository(
        server = ServerProfile(host = "example.com", port = 22),
        knownHostKey = { known },
        saveHostKey = { algorithm, fingerprint -> saved += algorithm to fingerprint },
        hostKeyDecisionHandler = HostKeyDecisionHandler { approve }
    )

    private fun hostKeyBlob(algorithm: String = "ssh-ed25519"): ByteArray {
        val name = algorithm.toByteArray(Charsets.UTF_8)
        val blob = ByteArray(4 + name.size + 32)
        blob[3] = name.size.toByte()
        name.copyInto(blob, 4)
        return blob
    }

    @Test
    fun getHostKeyWithNullTypeDoesNotThrow() {
        val repo = repository()
        assertTrue(repo.getHostKey("example.com", null).isEmpty())
        assertTrue(repo.getHostKey(null, null).isEmpty())
        assertTrue(repo.getHostKey().isEmpty())
        assertEquals("argossh-android", repo.getKnownHostsRepositoryID())
    }

    @Test
    fun addAndRemoveAcceptNullArguments() {
        val repo = repository()
        repo.add(null, null)
        repo.remove(null, null)
        repo.remove(null, null, null)
        repo.remove("example.com", null, hostKeyBlob())
    }

    @Test
    fun checkWithNullKeyReportsChanged() {
        assertEquals(HostKeyRepository.CHANGED, repository().check(null, null))
        assertEquals(HostKeyRepository.CHANGED, repository().check("example.com", ByteArray(2)))
    }

    @Test
    fun checkApprovesAndPinsNewKey() {
        val saved = mutableListOf<Pair<String, String>>()
        val repo = repository(saved = saved)
        assertEquals(HostKeyRepository.OK, repo.check(null, hostKeyBlob()))
        assertEquals(1, saved.size)
        assertEquals("ssh-ed25519", saved[0].first)
        assertTrue(saved[0].second.startsWith("SHA256:"))
    }

    @Test
    fun checkRejectsUnapprovedKey() {
        try {
            repository(approve = false).check("example.com", hostKeyBlob())
            fail("expected SshFailure")
        } catch (expected: SshFailure) {
            // blocked as designed
        }
    }
}
