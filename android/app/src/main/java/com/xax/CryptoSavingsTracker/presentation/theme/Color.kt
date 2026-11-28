package com.xax.CryptoSavingsTracker.presentation.theme

import androidx.compose.ui.graphics.Color

// Primary colors - matching iOS app's accessible color palette
val Primary = Color(0xFF0066CC) // Accessible blue
val PrimaryVariant = Color(0xFF004C99)
val OnPrimary = Color.White

val Secondary = Color(0xFF00875A) // Green for positive/gains
val SecondaryVariant = Color(0xFF006644)
val OnSecondary = Color.White

// Background colors
val Background = Color(0xFFFAFAFA)
val Surface = Color.White
val OnBackground = Color(0xFF1A1A1A)
val OnSurface = Color(0xFF1A1A1A)
val SecondaryText = Color(0xFF4A4A4A)

// Dark theme colors
val PrimaryDark = Color(0xFF66B3FF)
val PrimaryVariantDark = Color(0xFF3399FF)
val OnPrimaryDark = Color(0xFF003366)

val SecondaryDark = Color(0xFF66D9A3)
val SecondaryVariantDark = Color(0xFF33CC80)
val OnSecondaryDark = Color(0xFF003322)

val BackgroundDark = Color(0xFF121212)
val SurfaceDark = Color(0xFF1E1E1E)
val OnBackgroundDark = Color(0xFFE6E6E6)
val OnSurfaceDark = Color(0xFFE6E6E6)
val SecondaryTextDark = Color(0xFFD8D8DD)

// Status colors (accessible)
val PositiveGreen = Color(0xFF00875A)
val NegativeRed = Color(0xFFCC0000)
val WarningOrange = Color(0xFFB84D00) // Darkened from #CC6600 for WCAG AA contrast
val InfoBlue = Color(0xFF0066CC)

// Goal progress colors
val GoalOnTrack = Color(0xFF00875A)
val GoalBehind = Color(0xFFB84D00) // Darkened from #CC6600 for WCAG AA contrast
val GoalAtRisk = Color(0xFFCC0000)
val GoalCompleted = Color(0xFF0066CC)

// Crypto-specific colors (for asset type indicators)
val BitcoinOrange = Color(0xFFF7931A)
val EthereumBlue = Color(0xFF627EEA)
val StablecoinGreen = Color(0xFF26A17B)
val AltcoinPurple = Color(0xFF8B5CF6)

// Transaction colors
val DepositGreen = Color(0xFF00875A)
val WithdrawalRed = Color(0xFFCC0000)

// Accessible status colors (WCAG AA compliant)
val AccessibleGreen = Color(0xFF00875A)
val AccessibleRed = Color(0xFFCC0000)
val AccessibleYellow = Color(0xFFB84D00) // Darkened from #CC6600 for better contrast (5.4:1)
val AccessibleBlue = Color(0xFF0066CC)
val AccessibleGreenDark = SecondaryDark
val AccessibleRedDark = Color(0xFFFF7366)
val AccessibleYellowDark = Color(0xFFFFBD40)
