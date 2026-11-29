package com.xax.CryptoSavingsTracker.presentation.assets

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
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AccountBalance
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import androidx.navigation.NavController
import com.xax.CryptoSavingsTracker.domain.model.ChainIds
import com.xax.CryptoSavingsTracker.presentation.common.AmountFormatters
import com.xax.CryptoSavingsTracker.presentation.common.EmptyState
import com.xax.CryptoSavingsTracker.presentation.navigation.Screen
import com.xax.CryptoSavingsTracker.presentation.theme.BitcoinOrange
import com.xax.CryptoSavingsTracker.presentation.theme.Elevation
import com.xax.CryptoSavingsTracker.presentation.theme.EthereumBlue
import com.xax.CryptoSavingsTracker.presentation.theme.IconSize
import com.xax.CryptoSavingsTracker.presentation.theme.Spacing
import com.xax.CryptoSavingsTracker.presentation.theme.StablecoinGreen
import com.xax.CryptoSavingsTracker.presentation.theme.VisualComponentDefaults

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AssetsScreen(
    navController: NavController,
    viewModel: AssetListViewModel = hiltViewModel()
) {
    val uiState by viewModel.uiState.collectAsState()
    val snackbarHostState = remember { SnackbarHostState() }

    // Show error in snackbar
    val transientError = uiState.error.takeIf { uiState.sourceFailure == null }
    LaunchedEffect(transientError) {
        transientError?.let { error ->
            snackbarHostState.showSnackbar(error)
            viewModel.clearError()
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Assets") },
                actions = {
                    IconButton(onClick = { navController.navigate(Screen.Settings.route) }) {
                        Icon(Icons.Default.Settings, contentDescription = "Settings")
                    }
                }
            )
        },
        floatingActionButton = {
            if (uiState.assets.isNotEmpty() || uiState.sourceFailure != null) {
                FloatingActionButton(
                    containerColor = if (uiState.sourceFailure == null) {
                        VisualComponentDefaults.primaryActionContainer
                    } else {
                        MaterialTheme.colorScheme.secondaryContainer
                    },
                    contentColor = if (uiState.sourceFailure == null) {
                        VisualComponentDefaults.primaryActionContent
                    } else {
                        MaterialTheme.colorScheme.onSecondaryContainer
                    },
                    onClick = { navController.navigate(Screen.AddAsset.route) }
                ) {
                    Icon(Icons.Default.Add, contentDescription = "Add Asset")
                }
            }
        },
        snackbarHost = { SnackbarHost(snackbarHostState) }
    ) { paddingValues ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(paddingValues)
        ) {
            when {
                uiState.isLoading -> {
                    CircularProgressIndicator(
                        modifier = Modifier.align(Alignment.Center)
                    )
                }
                uiState.sourceFailure != null -> {
                    EmptyState(
                        icon = Icons.Default.AccountBalance,
                        title = "Asset data unavailable",
                        message = checkNotNull(uiState.sourceFailure),
                        actionLabel = "Retry",
                        onAction = viewModel::retry
                    )
                }
                uiState.assets.isEmpty() -> {
                    EmptyAssetsState(
                        onAddAsset = { navController.navigate(Screen.AddAsset.route) }
                    )
                }
                else -> {
                    LazyColumn(
                        contentPadding = PaddingValues(Spacing.md),
                        verticalArrangement = Arrangement.spacedBy(Spacing.sm)
                    ) {
                        items(
                        items = uiState.assets,
                        key = { it.asset.id }
                    ) { item ->
                            AssetCard(
                                item = item,
                                onClick = { navController.navigate(Screen.AssetDetail.createRoute(item.asset.id)) },
                                onLongClick = { viewModel.requestDeleteAsset(item.asset) }
                            )
                        }
                    }
                }
            }
        }

        // Delete confirmation dialog
        uiState.showDeleteConfirmation?.let { asset ->
            AlertDialog(
                onDismissRequest = viewModel::dismissDeleteConfirmation,
                title = { Text("Delete Asset") },
                text = {
                    Text("Are you sure you want to delete this ${asset.currency} asset? This will also remove all associated transactions.")
                },
                confirmButton = {
                    TextButton(onClick = viewModel::confirmDeleteAsset) {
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
@OptIn(ExperimentalFoundationApi::class)
private fun AssetCard(
    item: AssetListItem,
    onClick: () -> Unit,
    onLongClick: () -> Unit
) {
    val clipboardManager = LocalClipboardManager.current
    val asset = item.asset
    val currencyColor = getCurrencyColor(asset.currency)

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
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        imageVector = Icons.Default.AccountBalance,
                        contentDescription = null,
                        tint = currencyColor,
                        modifier = Modifier.size(IconSize.large)
                    )
                    Spacer(modifier = Modifier.width(Spacing.sm))
                    Column {
                        Text(
                            text = asset.currency,
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.Bold
                        )
                        if (!asset.chainId.isNullOrBlank()) {
                            Text(
                                text = ChainIds.displayName(asset.chainId),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }

                if (asset.isCryptoAsset) {
                    Card(
                        colors = CardDefaults.cardColors(
                            containerColor = MaterialTheme.colorScheme.primaryContainer.copy(alpha = 0.5f)
                        )
                    ) {
                        Text(
                            text = "Crypto",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.padding(horizontal = Spacing.xs, vertical = Spacing.xxs)
                        )
                    }
                }
            }

            if (!asset.address.isNullOrBlank()) {
                Spacer(modifier = Modifier.height(Spacing.sm))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = asset.shortAddress() ?: "",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    IconButton(
                        onClick = {
                            asset.address?.let {
                                clipboardManager.setText(AnnotatedString(it))
                            }
                        },
                        modifier = Modifier.size(IconSize.large)
                    ) {
                        Icon(
                            imageVector = Icons.Default.ContentCopy,
                            contentDescription = "Copy address",
                            modifier = Modifier.size(IconSize.small)
                        )
                    }
                }
            }

            Spacer(modifier = Modifier.height(Spacing.xs))

            if (item.totalBalance != null) {
                Text(
                    text = "Balance: ${
                        AmountFormatters.formatDisplayCurrencyAmount(
                            item.totalBalance,
                            asset.currency,
                            isCrypto = asset.isCryptoAsset
                        )
                    }",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                Text(
                    text = "Balance unavailable",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error
                )
                Text(
                    text = "Manual entries: ${
                        AmountFormatters.formatDisplayCurrencyAmount(
                            item.manualBalance,
                            asset.currency,
                            isCrypto = asset.isCryptoAsset
                        )
                    }",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                item.balanceIssue?.let { issue ->
                    Text(
                        text = issue,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.error
                    )
                }
            }
            item.usdValue?.let { usd ->
                Text(
                    text = "≈ $${AmountFormatters.formatDisplayAmount(usd, isCrypto = false)} USD",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}

@Composable
private fun EmptyAssetsState(
    onAddAsset: () -> Unit
) {
    EmptyState(
        icon = Icons.Default.AccountBalance,
        title = "No assets yet",
        message = "Add your first crypto wallet or fiat account to start tracking",
        actionLabel = "Add Asset",
        onAction = onAddAsset
    )
}

private fun getCurrencyColor(currency: String) = when (currency.uppercase()) {
    "BTC" -> BitcoinOrange
    "ETH" -> EthereumBlue
    "USDT", "USDC", "DAI" -> StablecoinGreen
    else -> EthereumBlue
}
