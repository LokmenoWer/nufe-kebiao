#!/bin/bash
# 从本地 Xcode 工具链生成测试包。不会使用开发者证书，也不会上传或公证。
set -euo pipefail
cd "$(dirname "$0")"
output="$PWD/build/Release"
mkdir -p "$output"
stage=$(mktemp -d "$PWD/build/pack.XXXXXX")
trap 'rm -rf "$stage"' EXIT

build_target() {
    local folder=$1 platform=$2
    shift 2
    echo "正在构建 $platform"
    xcodebuild -quiet -project Kebiao.xcodeproj -scheme Kebiao \
        -configuration Release -destination "generic/platform=$platform" \
        -derivedDataPath "$PWD/build/release-$folder" \
        DEVELOPMENT_TEAM= ONLY_ACTIVE_ARCH=NO "$@" build
}

package_app() {
    local source=$1 name=$2 archive=$3 destination=$4
    local bundle="$stage/$name.app"
    ditto "$source" "$bundle"
    codesign --verify --strict --deep "$bundle"
    ditto -c -k --sequesterRsrc --keepParent "$bundle" "$stage/$archive.zip"
    ditto -x -k "$stage/$archive.zip" "$stage/check-$archive"
    codesign --verify --strict --deep "$stage/check-$archive/$name.app"
    mkdir -p "$destination"
    # 只替换本脚本生成的同名应用，避免把上次构建的旧资源合并到新签名中。
    if [[ -e "$destination/$name.app" ]]; then
        mv "$destination/$name.app" "$stage/previous-$archive.app"
    fi
    mv "$bundle" "$destination/"
    mv -f "$stage/$archive.zip" "$output/"
    echo "$output/$archive.zip"
}

build_mac() {
    # 本机包与 Xcode 调试包使用不同的沙盒和钥匙串项目。
    build_target mac macOS "ARCHS=arm64 x86_64" CODE_SIGN_IDENTITY=- MAC_CONFIG=Local MAC_APP_GROUP= \
        BUNDLE_PREFIX=wiki.nufe.kebiao.mac.local
    local app="$PWD/build/release-mac/Build/Products/Release/Kebiao.app"
    local arch
    for arch in arm64 x86_64; do
        lipo "$app/Contents/MacOS/Kebiao" -verify_arch "$arch"
        lipo "$app/Contents/PlugIns/KebiaoWidgets.appex/Contents/MacOS/KebiaoWidgets" -verify_arch "$arch"
    done
    package_app "$app" 南财课表 南财课表-macOS "$output"
}

build_simulator() {
    build_target ios 'iOS Simulator' CODE_SIGN_IDENTITY=-
    local app="$PWD/build/release-ios/Build/Products/Release-iphonesimulator/Kebiao.app"
    lipo -archs "$app/Kebiao"
    package_app "$app" Kebiao 南财课表-iOS模拟器 "$output/Simulator"
}

check_device() {
    build_target device iOS CODE_SIGNING_ALLOWED=NO
    local app="$PWD/build/release-device/Build/Products/Release-iphoneos/Kebiao.app"
    lipo "$app/Kebiao" -verify_arch arm64
    lipo "$app/PlugIns/KebiaoWidgets.appex/KebiaoWidgets" -verify_arch arm64
    echo 'iPhone 和 iPad 真机目标编译通过。安装到设备前仍需在 Xcode 中签名。'
}

package_source() {
    local project="$stage/南财课表工程"
    local fixtures=android/app/src/test/resources/timetable
    mkdir -p "$project/apple/Kebiao.xcodeproj/xcshareddata/xcschemes" "$project/apple/Config"
    mkdir -p "$project/web/src/assets" "$project/examples" "$project/$fixtures"
    # 白名单收集源文件，避免打包个人签名配置、编译缓存和开发者本机状态。
    cp README.md 功能检查.md build.sh test-system-sync.sh test-simulator.sh .gitignore .swift-format Package.swift "$project/apple/"
    cp Config/{App,Base,UITests,Widgets}.xcconfig Config/Local.xcconfig.example \
        Config/{Info,WidgetInfo}.plist Config/{iOS,iOSLocal,Mac,MacLocal,MacWidget,MacWidgetLocal}.entitlements \
        "$project/apple/Config/"
    cp Kebiao.xcodeproj/project.pbxproj "$project/apple/Kebiao.xcodeproj/"
    cp Kebiao.xcodeproj/xcshareddata/xcschemes/Kebiao.xcscheme "$project/apple/Kebiao.xcodeproj/xcshareddata/xcschemes/"
    find Core Kebiao Tests Widgets UITests -type f \
        \( -name '*.swift' -o -name 'InfoPlist.strings' -o -path '*/AppIcon.icon/icon.json' \
        -o -path '*/AppIcon.icon/Assets/Calendar.png' \) -print0 | \
        while IFS= read -r -d '' file; do
            mkdir -p "$project/apple/$(dirname "$file")"
            cp "$file" "$project/apple/$file"
        done
    cp ../LICENSE ../semesters.json "$project/"
    cp ../web/src/assets/{xianlin.webp,xianlin-night.webp,README.md} "$project/web/src/assets/"
    cp ../examples/sample_timetable.json "$project/examples/"
    cp "../$fixtures/"{course.html,print-data.json,detail.json} "$project/$fixtures/"
    if [[ -d Previews ]]; then
        mkdir -p "$project/apple/Previews"
        cp Previews/*.png "$project/apple/Previews/"
    fi
    printf '%s\n' '# 南财课表' '' '用 Xcode 打开 [apple/Kebiao.xcodeproj](apple/Kebiao.xcodeproj)，选择 Kebiao 和目标设备。' \
        '' '详细步骤见 [使用与构建指南](apple/README.md)。请保留整个目录结构，插画、学期配置和测试样例位于相邻目录。' \
        '' '源码包包含原生客户端与离线测试所需文件。可选的本机演示服务器需从完整仓库启动。' > "$project/README.md"
    ditto -c -k --norsrc --keepParent "$project" "$stage/南财课表-Xcode工程.zip"
    mv -f "$stage/南财课表-Xcode工程.zip" "$output/"
    echo "$output/南财课表-Xcode工程.zip"
}

case "${1:-mac}" in
    mac) build_mac ;;
    simulator) build_simulator ;;
    device) check_device ;;
    source) package_source ;;
    all) build_mac; build_simulator; check_device; package_source ;;
    *) echo "用法  $0 [mac|simulator|device|source|all]" >&2; exit 2 ;;
esac
