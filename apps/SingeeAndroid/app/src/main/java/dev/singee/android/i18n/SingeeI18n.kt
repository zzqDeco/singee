// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.i18n

import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import androidx.annotation.StringRes
import java.util.Locale

/**
 * User-selectable display languages for Singee Android.
 *
 * Supports OS-level Per-App Language settings (Android 13+ `LocaleManager` + `locales_config.xml`)
 * as well as instant zero-restart in-app switching via a locale-overridden `Context`.
 */
enum class AppLanguage(
    val code: String,
    val bcp47Tag: String?,
    val autonym: String,
) {
    SYSTEM("system", null, ""),
    ZH_HANS("zh-Hans", "zh-CN", "简体中文"),
    ZH_HANT("zh-Hant", "zh-TW", "繁體中文"),
    EN("en", "en", "English"),
    JA("ja", "ja", "日本語"),
    KO("ko", "ko", "한국어"),
    FR("fr", "fr", "Français"),
    DE("de", "de", "Deutsch"),
    ;

    fun toLocale(): Locale? = bcp47Tag?.let { Locale.forLanguageTag(it) }

    companion object {
        const val PREFS_NAME = "singee_prefs"
        const val PREF_KEY = "app_language"

        fun fromCode(raw: String?): AppLanguage {
            val cleaned = raw?.trim()?.replace('_', '-') ?: return SYSTEM
            if (cleaned.isEmpty() || cleaned.equals("system", ignoreCase = true)) {
                return SYSTEM
            }
            val lower = cleaned.lowercase(Locale.ROOT)
            return when {
                lower.contains("hant") || lower.startsWith("zh-tw") || lower.startsWith("zh-hk") || lower.startsWith("zh-mo") -> ZH_HANT
                lower.startsWith("zh") -> ZH_HANS
                lower.startsWith("en") -> EN
                lower.startsWith("ja") -> JA
                lower.startsWith("ko") -> KO
                lower.startsWith("fr") -> FR
                lower.startsWith("de") -> DE
                else -> SYSTEM
            }
        }

        fun resolveSystemLanguage(locale: Locale = Locale.getDefault()): AppLanguage {
            val lang = locale.language.lowercase(Locale.ROOT)
            val script = locale.script.lowercase(Locale.ROOT)
            val country = locale.country.uppercase(Locale.ROOT)
            return when {
                lang.startsWith("zh") && (script == "hant" || country == "TW" || country == "HK" || country == "MO") -> ZH_HANT
                lang.startsWith("zh") -> ZH_HANS
                lang.startsWith("ja") -> JA
                lang.startsWith("ko") -> KO
                lang.startsWith("fr") -> FR
                lang.startsWith("de") -> DE
                else -> EN
            }
        }
    }
}

/**
 * Decoupled runtime localization provider for ViewModels, Services, ML engines, and Compose UI.
 */
class SingeeI18n(
    private val appContext: Context,
) {
    private val prefs = appContext.getSharedPreferences(AppLanguage.PREFS_NAME, Context.MODE_PRIVATE)

    @Volatile
    private var current: AppLanguage = loadInitialLanguage()

    @Volatile
    private var cachedContext: Context = buildLocalizedContext(appContext, current)

    fun currentLanguage(): AppLanguage = current

    fun resolvedLanguage(systemLocale: Locale = Locale.getDefault()): AppLanguage =
        if (current == AppLanguage.SYSTEM) AppLanguage.resolveSystemLanguage(systemLocale) else current

    fun setLanguage(language: AppLanguage) {
        current = language
        prefs.edit().putString(AppLanguage.PREF_KEY, language.code).apply()
        cachedContext = buildLocalizedContext(appContext, language)
        syncSystemPerAppLocale(language)
    }

    /**
     * Refreshes the cached locale context (for instance after system configuration updates).
     */
    fun refresh() {
        cachedContext = buildLocalizedContext(appContext, current)
    }

    /**
     * Returns a `Context` configured for [language] so Compose (`LocalContext`) and non-UI
     * components resolve `@StringRes` resources immediately without Activity recreation.
     */
    fun localizedContext(
        base: Context = appContext,
        language: AppLanguage = current,
    ): Context {
        if (base === appContext && language == current) {
            return cachedContext
        }
        return buildLocalizedContext(base, language)
    }

    /**
     * Resolves a localized string resource, stringifying positional format arguments so
     * XML catalogs using `%1$s`, `%2$s`, ... never fail on type-specifier mismatches.
     */
    fun str(@StringRes resId: Int, vararg args: Any): String {
        val ctx = cachedContext
        return if (args.isEmpty()) {
            ctx.getString(resId)
        } else {
            val stringArgs = Array<Any>(args.size) { idx -> args[idx].toString() }
            ctx.getString(resId, *stringArgs)
        }
    }

    private fun loadInitialLanguage(): AppLanguage {
        val stored = prefs.getString(AppLanguage.PREF_KEY, null)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val systemAppLocales = runCatching {
                appContext.getSystemService(LocaleManager::class.java)?.applicationLocales
            }.getOrNull()
            if (systemAppLocales != null && !systemAppLocales.isEmpty) {
                val osTag = systemAppLocales[0]?.toLanguageTag()
                val osLanguage = AppLanguage.fromCode(osTag)
                if (osLanguage != AppLanguage.SYSTEM) {
                    if (stored != osLanguage.code) {
                        prefs.edit().putString(AppLanguage.PREF_KEY, osLanguage.code).apply()
                    }
                    return osLanguage
                }
            }
        }
        return AppLanguage.fromCode(stored)
    }

    private fun syncSystemPerAppLocale(language: AppLanguage) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        runCatching {
            val manager = appContext.getSystemService(LocaleManager::class.java) ?: return
            val locales = if (language.bcp47Tag == null) {
                LocaleList.getEmptyLocaleList()
            } else {
                LocaleList.forLanguageTags(language.bcp47Tag)
            }
            manager.applicationLocales = locales
        }
    }

    companion object {
        fun buildLocalizedContext(base: Context, language: AppLanguage): Context {
            val locale = language.toLocale() ?: Locale.getDefault()
            val config = Configuration(base.resources.configuration)
            config.setLocales(LocaleList(locale))
            config.setLocale(locale)
            return base.createConfigurationContext(config)
        }
    }
}
