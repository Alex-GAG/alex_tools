#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
swift build "$@" --configuration release --product AlexTools
binary_dir="$(swift build "$@" --configuration release --show-bin-path)"

mkdir -p dist
staging="$(mktemp -d "$PWD/dist/.build-app.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/AlexTools.app"
installed="$PWD/dist/AlexTools.app"
resources="$bundle/Contents/Resources"
iconset="$staging/AppIcon.iconset"
mkdir -p "$bundle/Contents/MacOS" "$resources" "$iconset"

install -m 755 "$binary_dir/AlexTools" "$bundle/Contents/MacOS/AlexTools"
install -m 644 Assets/Info.plist "$bundle/Contents/Info.plist"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Assets/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" Assets/AppIcon.png \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
sips -z 64 64 Assets/AppIcon.png --out "$resources/BrandIcon.png" >/dev/null
sips -c 1050 1050 Assets/TrayIcon.png --out "$staging/TraySquare.png" >/dev/null
sips -z 17 17 "$staging/TraySquare.png" --out "$resources/TrayIcon.png" >/dev/null
sips -z 34 34 "$staging/TraySquare.png" --out "$resources/TrayIcon@2x.png" >/dev/null

identity="${ALEXTOOLS_CODESIGN_IDENTITY:-}"
previous_requirement=""
if [[ -d "$installed" ]]; then
    installed_signature="$(codesign --display --verbose=2 "$installed" 2>&1)"
    if [[ "$installed_signature" != *Signature=adhoc* ]]; then
        previous_requirement="$(codesign --display -r- "$installed" 2>&1 | sed -n 's/^designated => //p')"
        if [[ -z "$previous_requirement" ]]; then
            echo "Не удалось прочитать требование подписи предыдущей сборки AlexTools." >&2
            exit 1
        fi
        if [[ -z "$identity" ]]; then
            codesign --display --extract-certificates="$staging/previous-cert-" "$installed"
            identity="$(shasum -a 1 "$staging/previous-cert-0" | awk '{print $1}')"
        fi
    fi
fi

if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning |
        awk '/"AlexTools Local Code Signing"/ && !hash {hash = $2} END {print hash}')"
fi
if [[ -z "$identity" ]]; then
    identity=-
fi
if [[ "$identity" == "-" ]]; then
    if [[ -n "$previous_requirement" ]]; then
        echo "Предыдущая сборка использует сертификат. Укажите прежнюю подпись через ALEXTOOLS_CODESIGN_IDENTITY." >&2
        exit 1
    fi
    echo "Сборка с ad-hoc подписью. После обновления macOS может снова запросить разрешения." >&2
fi

codesign --force --sign "$identity" "$bundle"
codesign --verify --strict "$bundle"
if [[ -n "$previous_requirement" ]]; then
    if ! codesign --verify --strict -R "=$previous_requirement" "$bundle"; then
        echo "Подпись несовместима с предыдущей сборкой. Текущая копия AlexTools сохранена." >&2
        exit 1
    fi
fi
ditto -c -k --keepParent "$bundle" "$staging/AlexTools.zip"

rm -rf dist/AlexTools.app
mv "$bundle" dist/AlexTools.app
mv -f "$staging/AlexTools.zip" dist/AlexTools.zip
printf 'Готово: %s\n' "$PWD/dist/AlexTools.app" "$PWD/dist/AlexTools.zip"
