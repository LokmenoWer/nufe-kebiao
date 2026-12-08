package wiki.nufe.kebiao.widget

import org.junit.Assert.assertEquals
import org.junit.Test

class DayWidgetRoomTest {
    @Test
    fun compactRoomKeepsAlphanumericRoomCode() {
        assertEquals("Z2-112", compactRoom("仙林校区 德济楼 Z2-112"))
        assertEquals("JB404", compactRoom("仙林校区 博观楼 JB404"))
        assertEquals("JC406", compactRoom("仙林校区 博远楼 JC406"))
        assertEquals("Z2S206", compactRoom("德济楼Z2S206"))
    }

    @Test
    fun compactRoomKeepsBuildingForNumericOnlyRoom() {
        assertEquals("博观楼101", compactRoom("仙林校区 博观楼 101"))
        assertEquals("博观楼101", compactRoom("仙林校区博观楼101"))
        assertEquals("德济楼305", compactRoom("德济楼 305"))
        assertEquals("地点待定", compactRoom(""))
    }

    @Test
    fun fitRoomOnlyShortensWhenNeeded() {
        val measure: (String) -> Float = { it.length.toFloat() }
        assertEquals("A101", fitRoom("A101", 4f, measure))
        assertEquals("Z2-112", fitRoom("仙林校区 德济楼 Z2-112", 8f, measure))
        assertEquals("博观楼101", fitRoom("仙林校区 博观楼 101", 5f, measure))
    }
}
