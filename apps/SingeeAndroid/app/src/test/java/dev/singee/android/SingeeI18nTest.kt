// SPDX-License-Identifier: Apache-2.0

package dev.singee.android

import dev.singee.android.i18n.AppLanguage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory

class SingeeI18nTest {
    @Test
    fun appLanguageParsesCodesAndRegionVariants() {
        assertEquals(AppLanguage.SYSTEM, AppLanguage.fromCode(null))
        assertEquals(AppLanguage.SYSTEM, AppLanguage.fromCode(""))
        assertEquals(AppLanguage.SYSTEM, AppLanguage.fromCode("system"))
        assertEquals(AppLanguage.ZH_HANS, AppLanguage.fromCode("zh-Hans"))
        assertEquals(AppLanguage.ZH_HANS, AppLanguage.fromCode("zh-CN"))
        assertEquals(AppLanguage.ZH_HANS, AppLanguage.fromCode("zh_SG"))
        assertEquals(AppLanguage.ZH_HANT, AppLanguage.fromCode("zh-Hant"))
        assertEquals(AppLanguage.ZH_HANT, AppLanguage.fromCode("zh-TW"))
        assertEquals(AppLanguage.ZH_HANT, AppLanguage.fromCode("zh_HK"))
        assertEquals(AppLanguage.EN, AppLanguage.fromCode("en-US"))
        assertEquals(AppLanguage.JA, AppLanguage.fromCode("ja-JP"))
        assertEquals(AppLanguage.KO, AppLanguage.fromCode("ko-KR"))
        assertEquals(AppLanguage.FR, AppLanguage.fromCode("fr-CA"))
        assertEquals(AppLanguage.DE, AppLanguage.fromCode("de-AT"))
        assertEquals(AppLanguage.SYSTEM, AppLanguage.fromCode("unknown-XX"))
    }

    @Test
    fun resolveSystemLanguageMapsSupportedAndFallsBackToEnglish() {
        assertEquals(AppLanguage.ZH_HANS, AppLanguage.resolveSystemLanguage(Locale.SIMPLIFIED_CHINESE))
        assertEquals(AppLanguage.ZH_HANT, AppLanguage.resolveSystemLanguage(Locale.TRADITIONAL_CHINESE))
        assertEquals(AppLanguage.EN, AppLanguage.resolveSystemLanguage(Locale.US))
        assertEquals(AppLanguage.JA, AppLanguage.resolveSystemLanguage(Locale.JAPAN))
        assertEquals(AppLanguage.KO, AppLanguage.resolveSystemLanguage(Locale.KOREA))
        assertEquals(AppLanguage.FR, AppLanguage.resolveSystemLanguage(Locale.FRANCE))
        assertEquals(AppLanguage.DE, AppLanguage.resolveSystemLanguage(Locale.GERMANY))
        assertEquals(AppLanguage.EN, AppLanguage.resolveSystemLanguage(Locale.forLanguageTag("es-ES")))
    }

    @Test
    fun concreteLanguagesExposeAutonymsAndLocales() {
        assertNull(AppLanguage.SYSTEM.toLocale())
        val concrete = AppLanguage.entries.filter { it != AppLanguage.SYSTEM }
        assertEquals(7, concrete.size)
        for (lang in concrete) {
            assertFalse("Autonym empty for $lang", lang.autonym.isBlank())
            assertNotNull("Locale missing for $lang", lang.toLocale())
        }
    }

    @Test
    fun allSixLocaleStringXmlTablesHaveParityAndValidPlaceholders() {
        val resRoot = listOf(
            File("src/main/res"),
            File("app/src/main/res"),
        ).firstOrNull { it.isDirectory }
        assertNotNull("Could not locate Android src/main/res directory", resRoot)

        val folders = listOf(
            "values",
            "values-en",
            "values-zh",
            "values-zh-rCN",
            "values-zh-rTW",
            "values-zh-rHK",
            "values-ja",
            "values-ko",
            "values-fr",
            "values-de",
        )
        val placeholderRegex = Regex("%(\\d+)\\\$s")
        val tables = folders.associateWith { folder ->
            val xmlFile = File(resRoot!!, "$folder/strings.xml")
            assertTrue("Missing $xmlFile", xmlFile.isFile)
            parseStringResources(xmlFile)
        }

        val baseline = tables.getValue("values")
        assertTrue("Expected populated strings.xml", baseline.size > 20)
        assertTrue("Missing common_language_system", baseline.containsKey("common_language_system"))

        for ((folder, table) in tables) {
            assertEquals("Key mismatch in $folder", baseline.keys, table.keys)
            for ((key, value) in table) {
                assertFalse("Empty string for $key in $folder", value.isBlank())
                val baseArgs = placeholderRegex.findAll(baseline.getValue(key)).map { it.groupValues[1] }.toSet()
                val curArgs = placeholderRegex.findAll(value).map { it.groupValues[1] }.toSet()
                assertEquals("Placeholder mismatch for $key in $folder", baseArgs, curArgs)
            }
        }
    }

    private fun parseStringResources(xmlFile: File): Map<String, String> {
        val builder = DocumentBuilderFactory.newInstance().newDocumentBuilder()
        val doc = builder.parse(xmlFile)
        val nodes = doc.getElementsByTagName("string")
        val map = LinkedHashMap<String, String>()
        for (i in 0 until nodes.length) {
            val node = nodes.item(i)
            val name = node.attributes.getNamedItem("name").nodeValue
            map[name] = node.textContent
        }
        return map
    }
}
