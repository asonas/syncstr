package `as`.ason.syncstr

import org.junit.Assert.*
import org.junit.Test

class PlayQueueTest {
    @Test fun navigationKeepsOccurrencesAndHonorsPreviousThresholdAndRepeat() {
        val first = MusicItem("track", null, "", "", null, "Track", 1, 1, occurrence = "first")
        val queue = PlayQueue(listOf(first, first.copy(occurrence = "again")), 1)
        assertEquals("first", queue.copy(position = 2999).step(-1)?.current?.occurrence)
        assertEquals(queue, queue.copy(position = 3000).step(-1))
        assertNull(queue.step(1, completed = true))
        assertEquals(0, queue.copy(repeat = Repeat.ALL).step(1, completed = true)?.index)
        assertEquals(1, queue.copy(repeat = Repeat.ONE).step(1, completed = true)?.index)
        assertEquals(listOf("again", "first"), queue.shuffled().songs.map { it.occurrence })
    }
}
