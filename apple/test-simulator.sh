#!/bin/bash
# 只操作新建的空白模拟器。升级验证使用同签名标识的两个模拟器包，不接触真机。
set -euo pipefail
deviceType="iPhone-16-Pro-Max"
case "${1:-}" in
    widgets)
        [[ $# -eq 1 ]] || exit 2
        purpose=gallery
        ;;
    tablet)
        [[ $# -eq 1 ]] || exit 2
        purpose=pad
        deviceType="iPad-Pro-11-inch-M4-8GB"
        ;;
    upgrade)
        [[ $# -eq 3 ]] || { echo "用法  $0 upgrade 旧版.app 新版.app" >&2; exit 2; }
        purpose=upgrade
        old="$(cd "$2" && pwd)"
        new="$(cd "$3" && pwd)"
        for path in "$old" "$new"; do
            [[ "$(plutil -extract CFBundleIdentifier raw "$path/Info.plist")" == wiki.nufe.kebiao.apple ]]
            [[ "$(plutil -extract DTPlatformName raw "$path/Info.plist")" == iphonesimulator ]]
            codesign --verify --deep --strict "$path"
        done
        [[ "$(plutil -extract CFBundleVersion raw "$old/Info.plist")" -lt "$(plutil -extract CFBundleVersion raw "$new/Info.plist")" ]]
        ;;
    *) echo "用法  $0 widgets、$0 tablet 或 $0 upgrade 旧版.app 新版.app" >&2; exit 2 ;;
esac

cd "$(dirname "$0")"
name="NufeIntegrations-$purpose-$(uuidgen)"
device="$(xcrun simctl create "$name" "com.apple.CoreSimulator.SimDeviceType.$deviceType")"
cleanup() {
    if xcrun simctl list devices | grep -F "$name ($device)" >/dev/null; then
        xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
        xcrun simctl delete "$device"
    fi
}
trap cleanup EXIT
xcrun simctl bootstatus "$device" -b
xcrun simctl spawn "$device" defaults write NSGlobalDomain AppleLanguages -array zh-Hans en
xcrun simctl spawn "$device" defaults write NSGlobalDomain AppleLocale -string zh_CN
xcrun simctl shutdown "$device"
xcrun simctl bootstatus "$device" -b
flags=(-project Kebiao.xcodeproj -scheme Kebiao -configuration Debug
    -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$PWD/build/$purpose-tests"
    -parallel-testing-enabled NO BUNDLE_PREFIX=wiki.nufe.kebiao.qa
    APP_GROUP=group.wiki.nufe.kebiao.qa NUFE_INTEGRATION_TESTS=1)
if [[ "$purpose" == gallery ]]; then
    xcodebuild "${flags[@]}" -only-testing:KebiaoUITests/HomeWidgetTests test
elif [[ "$purpose" == pad ]]; then
    xcodebuild "${flags[@]}" -only-testing:KebiaoUITests/TabletChecks test
else
    xcodebuild -quiet "${flags[@]}" build-for-testing
    xcrun simctl install "$device" "$old"
    xcodebuild "${flags[@]}" -only-testing:KebiaoUITests/UpgradeChecks/testSeed test-without-building
    xcrun simctl install "$device" "$new"
    xcodebuild "${flags[@]}" -only-testing:KebiaoUITests/UpgradeChecks/testRead test-without-building
fi
