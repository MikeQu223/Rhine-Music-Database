package rhine.music.database.node

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class NodeStartRequestTest {
    @Test
    fun acceptsValidPortAndToken() {
        val request = NodeStartRequest.parse(43210, "0123456789abcdef")

        assertEquals(43210, request.port)
        assertEquals("0123456789abcdef", request.token)
    }

    @Test
    fun rejectsMissingPort() {
        assertThrows(IllegalArgumentException::class.java) {
            NodeStartRequest.parse(null, "0123456789abcdef")
        }
    }

    @Test
    fun rejectsOutOfRangePort() {
        listOf(0, -1, 65536).forEach { port ->
            assertThrows(port.toString(), IllegalArgumentException::class.java) {
                NodeStartRequest.parse(port, "0123456789abcdef")
            }
        }
    }

    @Test
    fun rejectsBlankToken() {
        listOf(null, "", "   ").forEach { token ->
            assertThrows(token ?: "null", IllegalArgumentException::class.java) {
                NodeStartRequest.parse(1234, token)
            }
        }
    }

    @Test
    fun rejectsShortToken() {
        assertThrows(IllegalArgumentException::class.java) {
            NodeStartRequest.parse(1234, "short")
        }
    }
}
