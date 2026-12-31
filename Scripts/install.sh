#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
umask 077
sourceApp="$PWD/.build/栖匣.app"
target="$HOME/Applications/栖匣.app"
legacy="$HOME/Applications/应用架.app"
mkdir -p "$HOME/Applications"
check_shelf() {
    [[ -d "$1" && ! -L "$1" && -x "$1/Contents/MacOS/AppShelf" &&
       "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist")" == local.appshelf.launcher ]]
    codesign --verify --strict "$1"
}
check_shelf "$sourceApp"
[[ "$(plutil -extract CFBundleDisplayName raw "$sourceApp/Contents/Info.plist")" == 栖匣 ]]
if [[ -L "$target" || -L "$legacy" || ( -e "$legacy" && -e "$target" ) ]]; then
    echo "存在软链接或两个同名入口，请先核对应用位置。"; exit 1
fi
old="$target"
if [[ -e "$legacy" ]]; then old="$legacy"; fi
if [[ -e "$old" ]]; then
    check_shelf "$old"
    if ps -axo comm= | grep -Fx "$old/Contents/MacOS/AppShelf" >/dev/null; then
        echo "请先退出旧版再更新栖匣。"; exit 1
    fi
    if [[ "$old" == "$legacy" ]] && grep -Fl '应用架.app/Contents/Resources/task-runner' "$HOME"/.codex/automations/*/automation.toml(N) </dev/null >/dev/null; then
        echo "仍有任务引用旧版启动路径，请先核对后迁移。"; exit 1
    fi
    previous="$(mktemp -d "$PWD/.build/earlier.XXXXXXXX")/original.zip"
    ditto -c -k --keepParent "$old" "$previous"
    unzip -tq "$previous"
fi
stage="$(mktemp -d "$HOME/Applications/.appshelf.XXXXXXXX")"
trap 'if [[ -e "$stage/original" && ! -e "$old" ]]; then mv "$stage/original" "$old"; fi; if [[ ! -e "$stage/original" ]]; then rm -rf "$stage"; fi' EXIT
ditto "$sourceApp" "$stage/栖匣.app"
check_shelf "$stage/栖匣.app"
if [[ -e "$old" ]]; then mv "$old" "$stage/original"; fi
mv "$stage/栖匣.app" "$target"
if ! codesign --verify --strict "$target"; then
    mv "$target" "$stage/failed"
    exit 1
fi
if [[ -d "$stage/original" ]]; then rm -rf "$stage/original"; fi
echo "已安装 $target"
