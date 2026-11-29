package com.xax.CryptoSavingsTracker.accessibility

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.test.junit4.createComposeRule
import com.xax.CryptoSavingsTracker.presentation.theme.CryptoSavingsTrackerTheme
import com.xax.CryptoSavingsTracker.presentation.theme.DesignSystemColors
import com.xax.CryptoSavingsTracker.presentation.theme.VisualComponentDefaults
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class MidnightAndAmberThemeTest {
    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun financial_roles_keep_contrast_in_fixed_and_dynamic_light_and_dark() {
        val assertions = mutableListOf<() -> Unit>()

        composeRule.setContent {
            val context = LocalContext.current
            for (darkTheme in listOf(false, true)) {
                val dynamicScheme = if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
                for (dynamicColor in listOf(false, true)) {
                    CryptoSavingsTrackerTheme(darkTheme = darkTheme, dynamicColor = dynamicColor) {
                        val scheme = MaterialTheme.colorScheme
                        val financial = DesignSystemColors.financial
                        val progressTrack = DesignSystemColors.progressTrack()
                        val primaryAction = VisualComponentDefaults.primaryActionColors()
                        SideEffect {
                            assertions += {
                                val mode = "dark=$darkTheme, dynamic=$dynamicColor"
                                assertEquals(Color(0xFFF5A623), primaryAction.containerColor)
                                assertEquals(Color(0xFF1A0F00), primaryAction.contentColor)
                                assertContrast(mode, primaryAction.contentColor, primaryAction.containerColor)
                                assertEquals(financial.error, scheme.error)
                                assertContrast(mode, scheme.onError, scheme.error)
                                assertContrast(mode, scheme.onErrorContainer, scheme.errorContainer)

                                if (dynamicColor) {
                                    assertEquals(dynamicScheme.primary, scheme.primary)
                                    assertEquals(dynamicScheme.surface, scheme.surface)
                                } else {
                                    assertEquals(
                                        if (darkTheme) Color(0xFF78AFFF) else Color(0xFF0052F5),
                                        scheme.primary
                                    )
                                    assertEquals(
                                        if (darkTheme) Color(0xFF0A0F1F) else Color(0xFFFAFBFD),
                                        scheme.background
                                    )
                                }

                                val statuses = listOf(financial.success, financial.warning, financial.error, financial.information)
                                assertEquals(4, statuses.distinct().size)
                                val surfaces = listOf(scheme.background, scheme.surface, scheme.surfaceContainerLow, scheme.surfaceContainer)
                                for (status in statuses) {
                                    for (surface in surfaces) {
                                        assertContrast(mode, status, surface)
                                        assertContrast(mode, status, financial.tint(status).compositeOver(surface))
                                    }
                                    assertContrast(mode, status, progressTrack, minimum = 3f)
                                }
                                for (surface in surfaces) {
                                    assertContrast(mode, financial.amountEmphasis, surface)
                                }
                            }
                        }
                    }
                }
            }
        }

        composeRule.runOnIdle {
            assertEquals(4, assertions.size)
            assertions.forEach { it() }
        }
    }

    private fun assertContrast(mode: String, foreground: Color, background: Color, minimum: Float = 4.5f) {
        val brighter = maxOf(foreground.luminance(), background.luminance())
        val darker = minOf(foreground.luminance(), background.luminance())
        val ratio = (brighter + 0.05f) / (darker + 0.05f)
        assertTrue("$mode: $foreground on $background has $ratio:1 contrast, expected $minimum:1", ratio >= minimum)
    }
}
