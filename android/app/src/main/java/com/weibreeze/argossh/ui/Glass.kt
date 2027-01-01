package com.weibreeze.argossh.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * Liquid-glass design layer (Wentao picked style 3 from the preview):
 * translucent frosted surfaces over the existing purple/blue glow,
 * one radius/spacing rhythm everywhere, blue accents unchanged.
 * Android has no backdrop blur in Compose below API 31 RenderEffect,
 * so the frosted look is layered translucency + top highlight edge +
 * hairline border, which reads the same in light and dark.
 */
object GlassTokens {
    val pagePadding: Dp = 16.dp
    val cardGap: Dp = 12.dp
    val cardPadding: Dp = 16.dp
    val rowGap: Dp = 10.dp
    val cardShape = RoundedCornerShape(22.dp)
    val insetShape = RoundedCornerShape(16.dp)
    val barShape = RoundedCornerShape(26.dp)
    val pillShape = RoundedCornerShape(999.dp)
    val bubbleShape = RoundedCornerShape(18.dp)
}

enum class GlassLevel { CARD, INSET, BAR, DIALOG }

@Composable
fun glassDark(): Boolean =
    MaterialTheme.colorScheme.background.luminance() < 0.5f

/** Frosted surface: vertical sheen gradient + hairline light border. */
@Composable
fun Modifier.glassSurface(
    shape: Shape = GlassTokens.cardShape,
    level: GlassLevel = GlassLevel.CARD,
    tint: Color? = null
): Modifier {
    val dark = glassDark()
    val base = tint ?: MaterialTheme.colorScheme.surface
    val (topAlpha, bottomAlpha, borderAlpha) = when (level) {
        GlassLevel.CARD -> Triple(0.78f, 0.62f, 0.35f)
        GlassLevel.INSET -> Triple(0.55f, 0.42f, 0.25f)
        GlassLevel.BAR -> Triple(0.85f, 0.72f, 0.40f)
        GlassLevel.DIALOG -> Triple(0.94f, 0.90f, 0.45f)
    }
    val sheen = if (dark) Color.White else Color.White
    return this
        .shadow(
            elevation = if (level == GlassLevel.BAR) 12.dp else 6.dp,
            shape = shape,
            ambientColor = Color.Black.copy(alpha = if (dark) 0.45f else 0.12f),
            spotColor = Color.Black.copy(alpha = if (dark) 0.45f else 0.12f)
        )
        .clip(shape)
        .background(
            Brush.verticalGradient(
                listOf(
                    base.copy(alpha = topAlpha),
                    base.copy(alpha = bottomAlpha)
                )
            )
        )
        .background(
            Brush.verticalGradient(
                listOf(
                    sheen.copy(alpha = if (dark) 0.10f else 0.35f),
                    Color.Transparent
                )
            )
        )
        .border(
            width = 1.dp,
            brush = Brush.verticalGradient(
                listOf(
                    sheen.copy(alpha = borderAlpha),
                    sheen.copy(alpha = borderAlpha * 0.35f)
                )
            ),
            shape = shape
        )
}

/** Full-width glass card; the one card used by every page. */
@Composable
fun GlassCard(
    modifier: Modifier = Modifier,
    level: GlassLevel = GlassLevel.CARD,
    contentPadding: Dp = GlassTokens.cardPadding,
    content: @Composable ColumnScope.() -> Unit
) {
    Box(
        modifier = modifier
            .fillMaxWidth()
            .glassSurface(GlassTokens.cardShape, level)
    ) {
        Column(Modifier.padding(contentPadding), content = content)
    }
}

/** Floating glass bar (bottom navigation, chat input, toolbars). */
@Composable
fun GlassBar(
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    Box(
        modifier = modifier.glassSurface(GlassTokens.barShape, GlassLevel.BAR)
    ) { content() }
}
