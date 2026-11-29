package com.xax.CryptoSavingsTracker.presentation.goals

import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Flag
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import androidx.navigation.NavController
import com.xax.CryptoSavingsTracker.domain.model.GoalLifecycleStatus
import com.xax.CryptoSavingsTracker.domain.usecase.goal.GoalWithProgress
import com.xax.CryptoSavingsTracker.presentation.common.AmountFormatters
import com.xax.CryptoSavingsTracker.presentation.common.EmptyState
import com.xax.CryptoSavingsTracker.presentation.navigation.Screen
import com.xax.CryptoSavingsTracker.presentation.theme.DesignSystemColors
import com.xax.CryptoSavingsTracker.presentation.theme.Elevation
import com.xax.CryptoSavingsTracker.presentation.theme.IconSize
import com.xax.CryptoSavingsTracker.presentation.theme.Spacing
import com.xax.CryptoSavingsTracker.presentation.theme.VisualComponentDefaults
import com.xax.CryptoSavingsTracker.presentation.theme.withTabularDigits
import java.time.format.DateTimeFormatter

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GoalsScreen(
    navController: NavController,
    viewModel: GoalListViewModel = hiltViewModel()
) {
    val uiState by viewModel.uiState.collectAsState()
    val snackbarHostState = remember { SnackbarHostState() }

    // Show error in snackbar
    LaunchedEffect(uiState.error) {
        uiState.error?.let { error ->
            snackbarHostState.showSnackbar(error)
            viewModel.clearError()
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Goals") },
                actions = {
                    IconButton(onClick = { navController.navigate(Screen.Settings.route) }) {
                        Icon(Icons.Default.Settings, contentDescription = "Settings")
                    }
                }
            )
        },
        floatingActionButton = {
            if (uiState.goals.isNotEmpty() || uiState.selectedFilter != GoalFilter.ALL) {
                FloatingActionButton(
                    containerColor = VisualComponentDefaults.primaryActionContainer,
                    contentColor = VisualComponentDefaults.primaryActionContent,
                    onClick = { navController.navigate(Screen.AddGoal.route) }
                ) {
                    Icon(Icons.Default.Add, contentDescription = "Add Goal")
                }
            }
        },
        snackbarHost = { SnackbarHost(snackbarHostState) }
    ) { paddingValues ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(paddingValues)
        ) {
            // Filter chips
            GoalFilterChips(
                selectedFilter = uiState.selectedFilter,
                onFilterSelected = viewModel::setFilter
            )

            if (uiState.isLoading) {
                Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center
                ) {
                    CircularProgressIndicator()
                }
            } else if (uiState.goals.isEmpty()) {
                EmptyGoalsState(
                    filter = uiState.selectedFilter,
                    onAddGoal = { navController.navigate(Screen.AddGoal.route) }
                )
            } else {
                LazyColumn(
                    contentPadding = PaddingValues(Spacing.md),
                    verticalArrangement = Arrangement.spacedBy(Spacing.sm)
                ) {
                    if (uiState.selectedFilter == GoalFilter.ALL || uiState.selectedFilter == GoalFilter.ACTIVE) {
                        if (uiState.unallocatedAssets.isNotEmpty()) {
                            item(key = "unallocated-assets-section") {
                                UnallocatedAssetsSection(
                                    items = uiState.unallocatedAssets,
                                    onAssetClick = { assetId ->
                                        navController.navigate(Screen.AssetSharing.createRoute(assetId))
                                    }
                                )
                            }
                        }
                    }

                    items(
                        items = uiState.goals,
                        key = { it.goal.id }
                    ) { goalWithProgress ->
                        GoalCard(
                            goalWithProgress = goalWithProgress,
                            onClick = { navController.navigate(Screen.GoalDetail.createRoute(goalWithProgress.goal.id)) },
                            onLongClick = { viewModel.requestDeleteGoal(goalWithProgress.goal) }
                        )
                    }
                }
            }
        }

        // Delete confirmation dialog
        uiState.showDeleteConfirmation?.let { goal ->
            AlertDialog(
                onDismissRequest = viewModel::dismissDeleteConfirmation,
                title = { Text("Delete Goal") },
                text = { Text("Are you sure you want to delete \"${goal.name}\"? This action cannot be undone.") },
                confirmButton = {
                    TextButton(onClick = viewModel::confirmDeleteGoal) {
                        Text("Delete", color = MaterialTheme.colorScheme.error)
                    }
                },
                dismissButton = {
                    TextButton(onClick = viewModel::dismissDeleteConfirmation) {
                        Text("Cancel")
                    }
                }
            )
        }
    }
}

@Composable
private fun GoalFilterChips(
    selectedFilter: GoalFilter,
    onFilterSelected: (GoalFilter) -> Unit
) {
    LazyRow(
        contentPadding = PaddingValues(horizontal = Spacing.md, vertical = Spacing.xs),
        horizontalArrangement = Arrangement.spacedBy(Spacing.xs)
    ) {
        items(GoalFilter.entries) { filter ->
            FilterChip(
                selected = selectedFilter == filter,
                onClick = { onFilterSelected(filter) },
                label = { Text(filter.displayName()) }
            )
        }
    }
}

private fun GoalFilter.displayName(): String = when (this) {
    GoalFilter.ALL -> "All"
    GoalFilter.ACTIVE -> "Active"
    GoalFilter.FINISHED -> "Finished"
    GoalFilter.CANCELLED -> "Cancelled"
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
private fun GoalCard(
    goalWithProgress: GoalWithProgress,
    onClick: () -> Unit,
    onLongClick: () -> Unit
) {
    val goal = goalWithProgress.goal
    val dateFormatter = remember { DateTimeFormatter.ofPattern("MMM d, yyyy") }
    val daysRemaining = goal.daysRemaining()
    val statusColor = when {
        goal.lifecycleStatus == GoalLifecycleStatus.FINISHED -> DesignSystemColors.financial.success
        goal.isOverdue() -> DesignSystemColors.financial.error
        daysRemaining < 30 -> DesignSystemColors.financial.warning
        else -> DesignSystemColors.financial.success
    }

    Card(
        modifier = Modifier
            .fillMaxWidth()
            .combinedClickable(
                onClick = onClick,
                onLongClick = onLongClick
            ),
        elevation = CardDefaults.cardElevation(defaultElevation = Elevation.card)
    ) {
        Column(
            modifier = Modifier.padding(Spacing.md)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    modifier = Modifier.weight(1f).padding(end = Spacing.xs),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (goal.emoji != null) {
                        Text(
                            text = goal.emoji,
                            style = MaterialTheme.typography.titleLarge,
                            modifier = Modifier.clearAndSetSemantics { }
                        )
                    } else {
                        Icon(
                            imageVector = Icons.Default.Flag,
                            contentDescription = null,
                            tint = statusColor,
                            modifier = Modifier.size(IconSize.standard)
                        )
                    }
                    Spacer(modifier = Modifier.width(Spacing.xs))
                    Text(
                        text = goal.name,
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                GoalLifecycleStatusBadge(status = goal.lifecycleStatus)
            }

            Spacer(modifier = Modifier.height(Spacing.sm))

            val fundedAmount = goalWithProgress.fundedAmount
            val progress = goalWithProgress.progress
            val progressPercent = goalWithProgress.progressPercent

            if (fundedAmount != null && progress != null && progressPercent != null) {
                // Progress and target amount (uses fundedAmount to match iOS)
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = AmountFormatters.formatDisplayCurrencyAmount(
                            fundedAmount,
                            goal.currency,
                            isCrypto = false
                        ),
                        style = MaterialTheme.typography.headlineSmall.withTabularDigits,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Text(
                        text = "$progressPercent%",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                        color = statusColor
                    )
                }
            } else {
                Text(
                    text = "Progress unavailable",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.error
                )
                goalWithProgress.financialDataIssue?.let { issue ->
                    Text(
                        text = issue,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error
                    )
                }
            }

            Text(
                text = "of ${AmountFormatters.formatDisplayCurrencyAmount(goal.targetAmount, goal.currency, isCrypto = false)}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )

            Spacer(modifier = Modifier.height(Spacing.xs))

            // Progress bar with real progress
            if (progress != null && progressPercent != null) {
                LinearProgressIndicator(
                    progress = { progress.toFloat().coerceIn(0f, 1f) },
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics {
                            contentDescription =
                                "${goal.name} progress: $progressPercent percent complete"
                        },
                    color = statusColor,
                    trackColor = DesignSystemColors.progressTrack()
                )
            }

            Spacer(modifier = Modifier.height(Spacing.xs))

            // Deadline info
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = "Deadline: ${goal.deadline.format(dateFormatter)}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                Text(
                    text = when {
                        goal.lifecycleStatus == GoalLifecycleStatus.FINISHED -> "Finished"
                        goal.isOverdue() -> "Overdue by ${-daysRemaining} days"
                        daysRemaining == 0L -> "Due today"
                        daysRemaining == 1L -> "1 day left"
                        daysRemaining < 7L -> "$daysRemaining days left"
                        daysRemaining < 30L -> "${daysRemaining / 7} weeks left"
                        daysRemaining < 365L -> "${daysRemaining / 30} months left"
                        else -> "${daysRemaining / 365} years left"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    fontWeight = FontWeight.Medium,
                    color = statusColor
                )
            }
        }
    }
}

@Composable
internal fun GoalLifecycleStatusBadge(status: GoalLifecycleStatus) {
    val financial = DesignSystemColors.financial
    val (label, color, icon) = when (status) {
        GoalLifecycleStatus.ACTIVE -> Triple("Active", financial.information, Icons.Default.Flag)
        GoalLifecycleStatus.FINISHED -> Triple("Finished", financial.success, Icons.Default.CheckCircle)
        GoalLifecycleStatus.CANCELLED -> Triple("Cancelled", financial.error, Icons.Default.Cancel)
        GoalLifecycleStatus.DELETED -> Triple("Deleted", financial.warning, Icons.Default.Delete)
    }

    Card(colors = CardDefaults.cardColors(containerColor = DesignSystemColors.statusContainer(color))) {
        Row(
            modifier = Modifier.padding(horizontal = Spacing.xs, vertical = Spacing.xxs),
            horizontalArrangement = Arrangement.spacedBy(Spacing.xxs),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(icon, contentDescription = null, tint = color, modifier = Modifier.size(IconSize.small))
            Text(text = label, style = MaterialTheme.typography.labelSmall, color = color)
        }
    }
}

@Composable
private fun EmptyGoalsState(
    filter: GoalFilter,
    onAddGoal: () -> Unit
) {
    EmptyState(
        icon = Icons.Default.Flag,
        title = if (filter == GoalFilter.ALL) "No goals yet" else "No ${filter.displayName().lowercase()} goals",
        message = if (filter == GoalFilter.ALL) {
            "Create your first savings goal to start tracking your progress"
        } else {
            "Goals with this status will appear here"
        },
        actionLabel = if (filter == GoalFilter.ALL) "Add Goal" else null,
        onAction = if (filter == GoalFilter.ALL) onAddGoal else null
    )
}
