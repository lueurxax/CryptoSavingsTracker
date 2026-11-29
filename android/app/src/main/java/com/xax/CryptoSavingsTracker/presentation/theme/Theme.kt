package com.xax.CryptoSavingsTracker.presentation.theme

import android.app.Activity
import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat

/**
 * App-wide shape system integrated with MaterialTheme.
 * Access via MaterialTheme.shapes.small, MaterialTheme.shapes.medium, etc.
 */
val AppShapes = Shapes(
    extraSmall = RoundedCornerShape(4.dp),   // Chips, small badges
    small = RoundedCornerShape(8.dp),        // Buttons, text fields
    medium = RoundedCornerShape(12.dp),      // Cards, list items
    large = RoundedCornerShape(16.dp),       // Bottom sheets, dialogs
    extraLarge = RoundedCornerShape(24.dp)   // Full-screen modals
)

private val LightColorScheme = lightColorScheme(
    primary = LightLink,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE4EDFF),
    onPrimaryContainer = Color(0xFF00317E),
    inversePrimary = DarkLink,
    secondary = LightSupportingInk,
    onSecondary = Color.White,
    secondaryContainer = LightGroupedSurface,
    onSecondaryContainer = LightInk,
    tertiary = LightSupportingInk,
    onTertiary = Color.White,
    tertiaryContainer = LightGroupedSurface,
    onTertiaryContainer = LightInk,
    background = LightCanvas,
    onBackground = LightInk,
    surface = LightCard,
    onSurface = LightInk,
    surfaceVariant = LightGroupedSurface,
    onSurfaceVariant = LightSupportingInk,
    surfaceDim = Color(0xFFE6EAF3),
    surfaceBright = LightCard,
    surfaceContainerLowest = LightCard,
    surfaceContainerLow = LightCanvas,
    surfaceContainer = LightGroupedSurface,
    surfaceContainerHigh = Color(0xFFEDF1F7),
    surfaceContainerHighest = Color(0xFFE5EAF4),
    inverseSurface = DarkGroupedSurface,
    inverseOnSurface = DarkInk,
    outline = Color(0xFF687386),
    outlineVariant = Color(0xFFD8DFEC)
)

private val DarkColorScheme = darkColorScheme(
    primary = DarkLink,
    onPrimary = Color(0xFF002F71),
    primaryContainer = Color(0xFF25385F),
    onPrimaryContainer = Color(0xFFD5E5FF),
    inversePrimary = LightLink,
    secondary = DarkSupportingInk,
    onSecondary = DarkCanvas,
    secondaryContainer = DarkGroupedSurface,
    onSecondaryContainer = DarkInk,
    tertiary = DarkSupportingInk,
    onTertiary = DarkCanvas,
    tertiaryContainer = DarkGroupedSurface,
    onTertiaryContainer = DarkInk,
    background = DarkCanvas,
    onBackground = DarkInk,
    surface = DarkCard,
    onSurface = DarkInk,
    surfaceVariant = DarkGroupedSurface,
    onSurfaceVariant = DarkSupportingInk,
    surfaceDim = DarkCanvas,
    surfaceBright = Color(0xFF303B55),
    surfaceContainerLowest = Color(0xFF05080F),
    surfaceContainerLow = DarkCard,
    surfaceContainer = DarkGroupedSurface,
    surfaceContainerHigh = Color(0xFF23304A),
    surfaceContainerHighest = Color(0xFF303B55),
    inverseSurface = LightGroupedSurface,
    inverseOnSurface = LightInk,
    outline = Color(0xFF9BA8C0),
    outlineVariant = Color(0xFF3B4A66)
)

internal fun fixedColorScheme(darkTheme: Boolean): ColorScheme =
    if (darkTheme) DarkColorScheme else LightColorScheme

internal fun ColorScheme.withFinancialErrorColors(darkTheme: Boolean): ColorScheme {
    val financial = financialPalette(darkTheme)
    return copy(
        error = financial.error,
        onError = if (darkTheme) DarkCanvas else Color.White,
        errorContainer = financial.tint(financial.error).compositeOver(surface),
        onErrorContainer = financial.error
    )
}

@Composable
fun CryptoSavingsTrackerTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    // Dynamic color is available on Android 12+
    dynamicColor: Boolean = true,
    content: @Composable () -> Unit
) {
    val colorScheme = when {
        dynamicColor && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S -> {
            val context = LocalContext.current
            if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
        }
        else -> fixedColorScheme(darkTheme)
    }.withFinancialErrorColors(darkTheme)

    val view = LocalView.current
    if (!view.isInEditMode) {
        SideEffect {
            val window = (view.context as? Activity)?.window ?: return@SideEffect
            WindowCompat.getInsetsController(window, view).isAppearanceLightStatusBars = !darkTheme
        }
    }

    CompositionLocalProvider(LocalDesignSystemDarkTheme provides darkTheme) {
        MaterialTheme(
            colorScheme = colorScheme,
            typography = Typography,
            shapes = AppShapes,
            content = content
        )
    }
}
