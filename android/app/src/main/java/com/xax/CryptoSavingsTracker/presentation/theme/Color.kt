package com.xax.CryptoSavingsTracker.presentation.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver

internal val AmberAction = Color(0xFFF5A623)
internal val OnAmberAction = Color(0xFF1A0F00)
internal val LightCanvas = Color(0xFFFAFBFD)
internal val LightCard = Color.White
internal val LightGroupedSurface = Color(0xFFF4F6FA)
internal val LightInk = Color(0xFF0A0F1F)
internal val LightSupportingInk = Color(0xFF50586A)
internal val LightLink = Color(0xFF0052F5)
internal val DarkCanvas = Color(0xFF0A0F1F)
internal val DarkCard = Color(0xFF121A2E)
internal val DarkGroupedSurface = Color(0xFF1B2540)
internal val DarkInk = Color.White
internal val DarkSupportingInk = Color(0xFFCBD3E4)
internal val DarkLink = Color(0xFF78AFFF)

@Immutable
internal data class FinancialPalette(
    val success: Color,
    val warning: Color,
    val error: Color,
    val information: Color,
    val amountEmphasis: Color,
    val tintAlpha: Float
) {
    fun tint(foreground: Color): Color = foreground.copy(alpha = tintAlpha)
}

internal fun financialPalette(darkTheme: Boolean): FinancialPalette =
    if (darkTheme) DarkFinancialPalette else LightFinancialPalette

private val LightFinancialPalette = FinancialPalette(
    success = Color(0xFF006B47),
    warning = Color(0xFFA24200),
    error = Color(0xFFB00020),
    information = Color(0xFF0057B8),
    amountEmphasis = Color(0xFF704100),
    tintAlpha = 0.10f
)

private val DarkFinancialPalette = FinancialPalette(
    success = Color(0xFF66D9A3),
    warning = Color(0xFFFFBA70),
    error = Color(0xFFFF837A),
    information = DarkLink,
    amountEmphasis = Color(0xFFFFD884),
    tintAlpha = 0.18f
)

internal val LocalDesignSystemDarkTheme = staticCompositionLocalOf<Boolean?> { null }

internal object DesignSystemColors {
    val financial: FinancialPalette
        @Composable get() = financialPalette(LocalDesignSystemDarkTheme.current ?: isSystemInDarkTheme())

    @Composable
    fun statusContainer(foreground: Color): Color =
        financial.tint(foreground).compositeOver(MaterialTheme.colorScheme.surface)

    @Composable
    fun progressTrack(): Color =
        if (LocalDesignSystemDarkTheme.current ?: isSystemInDarkTheme()) DarkProgressTrack else LightProgressTrack
}

private val LightProgressTrack = Color(0xFFCDD4E2)
private val DarkProgressTrack = Color(0xFF35425E)

// Network identity colors for asset icons.
val BitcoinOrange = Color(0xFFF7931A)
val EthereumBlue = Color(0xFF627EEA)
val StablecoinGreen = Color(0xFF26A17B)
