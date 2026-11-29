#!/usr/bin/env python3
"""Verify Midnight and Amber native palette alignment and normal text contrast."""

from pathlib import Path
import re

ROOT = Path(__file__).resolve().parent.parent
APPLE = ROOT / "ios/CryptoSavingsTracker/Utilities/DesignSystem/DesignSystemColors.swift"
ANDROID = ROOT / "android/app/src/main/java/com/xax/CryptoSavingsTracker/presentation/theme/Color.kt"
CSS = ROOT / "docs/design/colors_and_type.css"
HEX = r"[A-Fa-f0-9]{6}"


def lookup(pattern: str, source: str) -> str:
    matches = re.findall(pattern, source)
    if len(matches) != 1:
        raise ValueError(f"expected one match for {pattern!r}, found {len(matches)}")
    return matches[0]


def css_color(name: str, declarations: str) -> str:
    value = lookup(rf"--{name}:\s*([^;]+);", declarations)
    return re.sub(
        r"var\(--([\w-]+)\)",
        lambda match: css_color(match[1], declarations),
        value,
    )


def channels(value: str) -> tuple[float, ...]:
    return tuple(int(value[index:index + 2], 16) / 255 for index in (0, 2, 4))


def luminance(color: tuple[float, ...]) -> float:
    linear = [value / 12.92 if value <= 0.04045 else ((value + 0.055) / 1.055) ** 2.4 for value in color]
    return sum(channel * coefficient for channel, coefficient in zip(linear, (0.2126, 0.7152, 0.0722)))


def contrast(foreground: str, background: str, tint_alpha: float = 0) -> float:
    ink = channels(foreground)
    surface = channels(background)
    tinted = tuple(fg * tint_alpha + bg * (1 - tint_alpha) for fg, bg in zip(ink, surface))
    low, high = sorted((luminance(ink), luminance(tinted)))
    return (high + 0.05) / (low + 0.05)


def main() -> int:
    declarations, swift, kotlin = (path.read_text(encoding="utf-8") for path in (CSS, APPLE, ANDROID))
    css = declarations.split("}", 1)[0]
    issues = []
    ratios = {}

    def require(label: str, actual: list[str], expected: list[str]) -> None:
        if actual != expected:
            issues.append(f"{label}: {actual} differs from CSS {expected}")

    def named_css(name: str) -> list[str]:
        return re.findall(rf"#({HEX})", css_color(name, css).upper())

    def swift_colors(name: str) -> list[str]:
        implementation = lookup(f"func {name}" + r"\([^{]+\{([^}]+)\}", swift)
        highlight = lookup(rf"\blet amberHighlight = rgb\(0x({HEX})\)", swift)
        implementation = implementation.replace("amberHighlight", f"0x{highlight}")
        return [value.upper() for value in reversed(re.findall(rf"0x({HEX})", implementation))]

    def minimum(
        label: str, colors: list[tuple[str, str]], alpha: float = 0, minimum_ratio: float = 4.5
    ) -> None:
        ratio = min(contrast(fg, bg, alpha) for fg, bg in colors)
        ratios[label] = ratio
        if ratio < minimum_ratio:
            issues.append(f"{label}: contrast {ratio:.2f}:1 is below {minimum_ratio:g}:1")

    for role, apple, android in (
        ("brand-primary", "amber", "AmberAction"),
        ("fg-on-primary", "onPrimary", "OnAmberAction"),
    ):
        expected = named_css(role)
        require(f"Swift {role}", [lookup(rf"\blet {apple} = rgb\(0x({HEX})\)", swift).upper()], expected)
        require(f"Android {role}", [lookup(rf"\bval {android} = Color\(0xFF({HEX})\)", kotlin).upper()], expected)

    for role, apple, kotlin_light, kotlin_dark in (
        ("bg", "canvas", "LightCanvas", "DarkCanvas"),
        ("link", "link", "LightLink", "DarkLink"),
    ):
        expected = named_css(role)
        require(f"Swift {role}", swift_colors(apple), expected)
        require(
            f"Android {role}",
            [lookup(rf"\bval {name} = Color\(0xFF({HEX})\)", kotlin).upper() for name in (kotlin_light, kotlin_dark)],
            expected,
        )

    android_palettes = [
        lookup(rf"(?s)val {appearance}FinancialPalette = FinancialPalette\((.*?)\n\)", kotlin)
        for appearance in ("Light", "Dark")
    ]
    for role, apple, android in (
        ("success", "success", "success"),
        ("warning", "warning", "warning"),
        ("error", "error", "error"),
        ("info", "info", "information"),
        ("fg-emphasis", "emphasis", "amountEmphasis"),
    ):
        expected = named_css(role)
        require(f"Swift {role}", swift_colors(apple), expected)
        values = []
        for palette in android_palettes:
            value = lookup(rf"\b{android}\s*=\s*(Color\(0xFF{HEX}\)|DarkLink)", palette)
            values.append(named_css("link")[1] if value == "DarkLink" else value[-7:-1].upper())
        require(f"Android {role}", values, expected)

    ink = named_css("fg-on-primary")[0]
    primary = named_css("action-primary-fill")
    pressed = named_css("action-primary-pressed")
    require("flat primary fill", primary, named_css("brand-primary"))
    require("Swift primary pressed", [lookup(rf"\blet amberPressed = rgb\(0x({HEX})\)", swift).upper()], pressed)
    for role, apple in (
        ("action-secondary-stroke", "secondaryActionStroke"),
        ("action-secondary-pressed", "secondaryActionPressed"),
    ):
        require(f"Swift {role}", swift_colors(apple), named_css(role))
    minimum("primary action rest and press", [(ink, fill) for fill in primary + pressed])
    alpha = (0.10, 0.18)
    for index, appearance in enumerate(("light", "dark")):
        surfaces = [named_css(name)[index] for name in ("bg", "bg-elevated", "surface-2")]
        minimum(
            f"{appearance} secondary action outline",
            [(named_css("action-secondary-stroke")[index], surface) for surface in surfaces],
            minimum_ratio=3,
        )
        minimum(
            f"{appearance} secondary pressed label",
            [(named_css("fg-1")[index], named_css("action-secondary-pressed")[index])],
        )
        for role in ("fg-1", "fg-2", "fg-emphasis", "link", "success", "warning", "error", "info"):
            pairs = [(named_css(role)[index], surface) for surface in surfaces]
            minimum(f"{appearance} {role}", pairs)
            if role in ("success", "warning", "error", "info"):
                minimum(f"{appearance} {role} over status tint", pairs, alpha[index])

    for label, ratio in ratios.items():
        print(f"{label}: {ratio:.2f}:1")
    for issue in issues:
        print(issue)
    if not issues:
        print("Midnight and Amber palette and text contrast checks passed.")
    return int(bool(issues))


if __name__ == "__main__":
    raise SystemExit(main())
