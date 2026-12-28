#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
sourceApp="$PWD/.build/应用架.app"
target="$HOME/Applications/应用架.app"
codesign --verify --strict "$sourceApp"
[[ "$(plutil -extract CFBundleIdentifier raw "$sourceApp/Contents/Info.plist")" == local.appshelf.launcher ]]
mkdir -p "$HOME/Applications"
if [[ -L "$target" ]]; then echo "目标是软链接，保留原状。"; exit 1; fi
if [[ -e "$target" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" == local.appshelf.launcher ]] || { echo "已存在同名其他应用，保留原状。"; exit 1; }
    if pgrep -f "^$target/Contents/MacOS/AppShelf" >/dev/null; then
        echo "请先退出应用架。"
        exit 1
    fi
    previous="$PWD/.build/earlier-$(date +%Y%m%d-%H%M%S).zip"
    ditto -c -k --keepParent "$target" "$previous"
    unzip -tq "$previous"
fi
stage="$(mktemp -d "$HOME/Applications/.appshelf.XXXXXXXX")"
trap 'if [[ -e "$stage/original" && ! -e "$target" ]]; then mv "$stage/original" "$target"; fi; if [[ ! -e "$stage/original" ]]; then rm -rf "$stage"; fi' EXIT
ditto "$sourceApp" "$stage/应用架.app"
codesign --verify --strict "$stage/应用架.app"
if [[ -e "$target" ]]; then mv "$target" "$stage/original"; fi
mv "$stage/应用架.app" "$target"
if [[ -e "$stage/original" ]]; then rm -rf "$stage/original"; fi
codesign --verify --strict "$target"
echo "已安装 $target"
