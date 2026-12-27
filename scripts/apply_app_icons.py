#!/usr/bin/env python3
"""Apply Cyber Pantheon Remote Terminal App Icon to Android (Legacy + Adaptive API 26+), iOS, Web, and Play Store."""

from __future__ import annotations

import json
import sys
from pathlib import Path
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
APP_DIR = REPO_ROOT / 'app'
ICON_SRC = APP_DIR / 'assets' / 'icon' / 'app_icon.png'
ADAPTIVE_FG_SRC = APP_DIR / 'assets' / 'icon' / 'app_icon_adaptive_fg.png'
PLAY_ICON_DST = REPO_ROOT / 'store' / 'google_play' / 'app_icon_512.png'

ANDROID_LEGACY_SIZES = {
    'mipmap-mdpi': 48,
    'mipmap-hdpi': 72,
    'mipmap-xhdpi': 96,
    'mipmap-xxhdpi': 144,
    'mipmap-xxxhdpi': 192,
}

ANDROID_ADAPTIVE_FG_SIZES = {
    'drawable-mdpi': 108,
    'drawable-hdpi': 162,
    'drawable-xhdpi': 216,
    'drawable-xxhdpi': 324,
    'drawable-xxxhdpi': 432,
}

# Deep terminal midnight navy matching Game Artist's adaptive foreground spec
ADAPTIVE_BG_HEX = '#0B0F1F'


def apply_android(im_legacy_rgba: Image.Image, im_fg_rgba: Image.Image) -> None:
    res_dir = APP_DIR / 'android' / 'app' / 'src' / 'main' / 'res'
    if not res_dir.exists():
        print('[icon] app/android res dir not present; skipping Android icons.')
        return

    # 1. Legacy mipmap-* launcher icons (full-bleed square artwork)
    for folder, px in ANDROID_LEGACY_SIZES.items():
        dst = res_dir / folder / 'ic_launcher.png'
        dst.parent.mkdir(parents=True, exist_ok=True)
        im_legacy_rgba.resize((px, px), Image.Resampling.LANCZOS).save(dst, 'PNG')

    # 2. Adaptive Icon foreground drawables (API 26+, safe-zone transparent foreground)
    for folder, px in ANDROID_ADAPTIVE_FG_SIZES.items():
        dst = res_dir / folder / 'ic_launcher_foreground.png'
        dst.parent.mkdir(parents=True, exist_ok=True)
        im_fg_rgba.resize((px, px), Image.Resampling.LANCZOS).save(dst, 'PNG')

    # 3. Adaptive Icon background color resource
    values_dir = res_dir / 'values'
    values_dir.mkdir(parents=True, exist_ok=True)
    (values_dir / 'ic_launcher_background.xml').write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<resources>\n'
        f'    <color name="ic_launcher_background">{ADAPTIVE_BG_HEX}</color>\n'
        '</resources>\n',
        encoding='utf-8',
    )

    # 4. Adaptive Icon XML descriptor (API 26+)
    anydpi_dir = res_dir / 'mipmap-anydpi-v26'
    anydpi_dir.mkdir(parents=True, exist_ok=True)
    (anydpi_dir / 'ic_launcher.xml').write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@drawable/ic_launcher_foreground"/>\n'
        '</adaptive-icon>\n',
        encoding='utf-8',
    )

    manifest = APP_DIR / 'android' / 'app' / 'src' / 'main' / 'AndroidManifest.xml'
    if manifest.exists():
        txt = manifest.read_text(encoding='utf-8')
        assert 'android:icon="@mipmap/ic_launcher"' in txt, (
            'AndroidManifest.xml missing android:icon="@mipmap/ic_launcher"'
        )
    print(f'[icon] Applied Android Legacy + Adaptive (API 26+, {ADAPTIVE_BG_HEX}) launcher icons.')


def apply_ios(im_rgb: Image.Image) -> None:
    appicon_dir = APP_DIR / 'ios' / 'Runner' / 'Assets.xcassets' / 'AppIcon.appiconset'
    contents_path = appicon_dir / 'Contents.json'
    if not contents_path.exists():
        print('[icon] app/ios AppIcon.appiconset not present; skipping iOS icons.')
        return

    data = json.loads(contents_path.read_text(encoding='utf-8'))
    count = 0
    for entry in data.get('images', []):
        filename = entry.get('filename')
        size_str = entry.get('size', '')
        scale_str = entry.get('scale', '1x')
        if not filename or 'x' not in size_str:
            continue
        base_pt = float(size_str.split('x')[0])
        scale = float(scale_str.replace('x', ''))
        px = max(1, int(round(base_pt * scale)))
        # Apple requires opaque RGB PNGs with no alpha channel for AppIcon
        im_rgb.resize((px, px), Image.Resampling.LANCZOS).save(appicon_dir / filename, 'PNG')
        count += 1
    print(f'[icon] Applied {count} iOS AppIcon.appiconset PNGs (opaque RGB).')


def apply_web(im_rgba: Image.Image) -> None:
    web_dir = APP_DIR / 'web'
    if not web_dir.exists():
        return
    icons_dir = web_dir / 'icons'
    icons_dir.mkdir(parents=True, exist_ok=True)
    for name, px in [
        ('Icon-192.png', 192),
        ('Icon-512.png', 512),
        ('Icon-maskable-192.png', 192),
        ('Icon-maskable-512.png', 512),
    ]:
        im_rgba.resize((px, px), Image.Resampling.LANCZOS).save(icons_dir / name, 'PNG')
    im_rgba.resize((64, 64), Image.Resampling.LANCZOS).save(web_dir / 'favicon.png', 'PNG')
    print('[icon] Applied Web icons & favicon.')


def sync_play_store_icon(im_rgb: Image.Image) -> None:
    if PLAY_ICON_DST.parent.exists() and not PLAY_ICON_DST.exists():
        im_rgb.resize((512, 512), Image.Resampling.LANCZOS).save(PLAY_ICON_DST, 'PNG')
        print(f'[icon] Generated Google Play 512x512 icon: {PLAY_ICON_DST}')


def main() -> int:
    if not ICON_SRC.exists():
        print(f'[icon] ERROR: missing source icon {ICON_SRC}', file=sys.stderr)
        return 1
    with Image.open(ICON_SRC) as src:
        im_rgba = src.convert('RGBA')
        im_rgb = src.convert('RGB')
        if ADAPTIVE_FG_SRC.exists():
            with Image.open(ADAPTIVE_FG_SRC) as fg_src:
                im_fg_rgba = fg_src.convert('RGBA')
                print(f'[icon] Using dedicated Adaptive Foreground: {ADAPTIVE_FG_SRC.name}')
                apply_android(im_rgba, im_fg_rgba)
        else:
            apply_android(im_rgba, im_rgba)
        apply_ios(im_rgb)
        apply_web(im_rgba)
        sync_play_store_icon(im_rgb)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
