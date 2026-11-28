package com.xax.CryptoSavingsTracker.presentation.theme

import androidx.compose.foundation.BorderStroke
import androidx.compose.material3.CardColors
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.dp

object VisualComponentDefaults {
    @Composable
    fun planningHeaderCardColors(): CardColors {
        return CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    }

    @Composable
    fun planningGoalRowCardColors(): CardColors {
        return CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    }

    @Composable
    fun dashboardSummaryCardColors(): CardColors {
        return CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    }

    @Composable
    fun goalDashboardPrimaryCardColors(): CardColors {
        return CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surfaceContainerLow
        )
    }

    @Composable
    fun goalDashboardSecondaryCardColors(): CardColors {
        return CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surfaceContainer
        )
    }

    @Composable
    fun goalDashboardEmphasisCardColors(): CardColors {
        return CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.42f)
        )
    }

    @Composable
    fun settingsSectionRowColors(): CardColors {
        return CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface)
    }

    @Composable
    fun planningHeaderCardBorder(): BorderStroke {
        return BorderStroke(1.dp, planningSurfaceStroke())
    }

    @Composable
    fun planningGoalRowCardBorder(): BorderStroke {
        return BorderStroke(1.dp, planningSurfaceStroke())
    }

    @Composable
    fun dashboardSummaryCardBorder(): BorderStroke {
        return BorderStroke(1.dp, planningSurfaceStroke())
    }

    @Composable
    fun goalDashboardCardBorder(): BorderStroke {
        return BorderStroke(1.dp, planningSurfaceStroke())
    }

    @Composable
    fun settingsSectionRowBorder(): BorderStroke {
        return BorderStroke(1.dp, planningSurfaceStroke())
    }

    @Composable
    fun planningHeaderCardElevation() = CardDefaults.cardElevation(
        defaultElevation = Elevation.card,
        pressedElevation = Elevation.none
    )

    @Composable
    fun planningGoalRowCardElevation() = CardDefaults.cardElevation(
        defaultElevation = Elevation.none,
        pressedElevation = Elevation.none
    )

    @Composable
    fun dashboardSummaryCardElevation() = CardDefaults.cardElevation(
        defaultElevation = Elevation.card,
        pressedElevation = Elevation.none
    )

    @Composable
    fun goalDashboardCardElevation() = CardDefaults.cardElevation(
        defaultElevation = Elevation.none,
        pressedElevation = Elevation.none
    )

    @Composable
    fun settingsSectionRowElevation() = CardDefaults.cardElevation(
        defaultElevation = Elevation.none,
        pressedElevation = Elevation.none
    )

    @Composable
    private fun planningSurfaceStroke(): Color {
        return MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.72f)
    }

    @Composable
    fun statusSuccessColor(): Color = statusColor(AccessibleGreen, AccessibleGreenDark)

    @Composable
    fun statusWarningColor(): Color = statusColor(AccessibleYellow, AccessibleYellowDark)

    @Composable
    fun statusErrorColor(): Color = statusColor(AccessibleRed, AccessibleRedDark)

    @Composable
    fun statusInfoColor(): Color = MaterialTheme.colorScheme.primary

    @Composable
    private fun statusColor(light: Color, dark: Color): Color =
        if (MaterialTheme.colorScheme.surface.luminance() < 0.5f) dark else light
}
