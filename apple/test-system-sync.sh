#!/bin/bash
# 只给本次创建的空白模拟器内的测试进程预授权。QA App 通过界面测试自己的首次授权流程。
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-sync}" in
    sync) suite=SystemSyncTests ;;
    calendar-first) suite=CalendarFirstTests ;;
    notifications) suite=SystemSyncTests/testLocalNotificationQueueAndPrivacy ;;
    delivery) suite=NotificationDeliveryTests ;;
    *) echo '用法  ./test-system-sync.sh [sync|calendar-first|notifications|delivery]' >&2; exit 2 ;;
esac
name="NufeIntegrations-$(uuidgen)"
device="$(xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro-Max)"
cleanup() {
    if xcrun simctl list devices | grep -F "$name ($device)" >/dev/null; then
        xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
        xcrun simctl delete "$device"
    fi
}
trap cleanup EXIT
xcrun simctl bootstatus "$device" -b
build="$PWD/build/system-sync-tests"
flags=(-jobs 5 -project Kebiao.xcodeproj -scheme Kebiao -configuration Debug
    -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$build"
    -parallel-testing-enabled NO BUNDLE_PREFIX=wiki.nufe.kebiao.qa
    APP_GROUP=group.wiki.nufe.kebiao.qa NUFE_PLANNER_TESTS=1
    -only-testing:"KebiaoUITests/$suite")
xcodebuild -quiet "${flags[@]}" build-for-testing
for app in "$build/Build/Products/Debug-iphonesimulator/"{Kebiao,KebiaoUITests-Runner}.app; do
    bundle="$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
    [[ "$bundle" == wiki.nufe.kebiao.qa || "$bundle" == wiki.nufe.kebiao.qa.uitests.xctrunner ]]
    xcrun simctl install "$device" "$app"
    if [[ "$suite" != NotificationDeliveryTests && "$bundle" == wiki.nufe.kebiao.qa.uitests.xctrunner ]]; then
        xcrun simctl privacy "$device" grant reminders "$bundle"
        xcrun simctl privacy "$device" grant calendar "$bundle"
    fi
done
xcodebuild "${flags[@]}" test-without-building
