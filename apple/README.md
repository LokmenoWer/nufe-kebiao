# 南财课表 · Apple 原生应用

面向南京财经大学学生的非官方课表工具。支持 iOS 17、iPadOS 17 和 macOS 14 及以上版本。主界面使用 SwiftUI，Mac 版独立运行。项目还包含 WidgetKit 扩展、快捷指令、iPhone 实时活动、命令行测试和界面测试。

<p align="center">
  <img src="Previews/day.png" width="29%" alt="iPhone 上的日课表和下一节课">
  <img src="Previews/week.png" width="29%" alt="iPhone 深色周课表">
  <img src="Previews/study.png" width="29%" alt="学业、考试与待办入口">
</p>

## 第一次使用

1. 在 Mac 上打开构建好的「南财课表.app」，或用 Xcode 打开 [Kebiao.xcodeproj](Kebiao.xcodeproj)，选择 `Kebiao` 方案和目标设备后运行。
2. 选择「体验示例课表」即可离线试用。示例数据随日期滚动。退出示例后，可选择自己的数据来源。
3. 点日期选择教学周，左右轻扫或点箭头切周，点课次打开详情。右上角的「＋」可以加课、添加考试和待办、分享当周图片。通过书本按钮进入学期总览，可切换学期、查询每次上课的日期。
4. 在「我的」中设置通知、外观、成绩遮挡和小组件权限。提醒和小组件使用常用学期，临时查看历史学期不会改动这些安排。

### 选择数据来源

| 欢迎页入口 | 使用范围 | 需要了解的事项 |
| --- | --- | --- |
| 从学校教务系统导入 | 个人课表、成绩、考试、通知、培养方案、教室及开课查询、选课批次和余量等 | 在学校的统一认证页面登录。校方可能限制网络入口或要求验证。选课只查询，办理选课请使用学校系统。 |
| 连接南财课表服务 | 连接仓库后端，还可查看服务器同步状态、管理订阅和邮件、设置服务器 WebVPN、编辑选课计划 | 支持扫码、账号密码及学校要求的手动验证。选择密码登录时，密码会提交给所填站点。请先核对站点及其使用说明。 |
| 手动创建 | 自建学期、上课时间、周次和地点，编辑课程、考试及待办 | 无需账号或服务器。可以在「我的 → 本机学期」中维护多个学期。 |
| 导入文件 | 读取南财课表 JSON 或本应用的加密备份 | 可用 [示例 JSON](../examples/sample_timetable.json) 试导入。缺少校历时核对第 1 周周一，开学周内选任意一天即可自动对齐。 |
| 订阅链接 | 通过已有的 `/widget/…​.json` 或 `/mobile/…​.json` 链接读取本周、下周和下一场考试 | 链接本身就是访问凭据。只读取服务提供的时间范围，不获取账号权限。此模式下不能给订阅课表加课。 |

课程、考试、校历、待办和提醒按北京时间排列。直连和服务模式会缓存已取得的课表与部分学业记录。会话过期时可先使用缓存，再登录原账号。缺少权限、学期数据、校园网或有效会话时，部分教务查询可能不可用。

## 常用功能

- **课表**支持日视图、周视图、课程搜索、调课记录、冲突提示、备注和颜色。较宽的 iPad 和 Mac 窗口可并排查看每天的安排与整周课表。辅助功能大字号会将周视图改为分日列表。
- **学业**提供考试、待办、成绩与过程性成绩、学期趋势、毕业进度、教务通知、等级考试、教材、学籍、同班同学、空教室、教室课表、全校开课、行政班课表和共同空档。入口随数据来源变化。直连模式的趋势只统计已在本机查询过的学期。
- **选课**在连接南财课表服务后可为一个批次排序最多 10 个志愿。核对模式和志愿后需要明确确认才会保存到服务器。并行提交可能选中多门，不自动退课。服务器执行结果和学校最终记录均需核对。
- **提醒**在「我的 → 通知与提醒」中按需开启。课程和考试可提前 1 至 120 分钟提醒，考试还可在前一天 20:00 汇总。应用按时间先后安排最近 60 条本机通知，更新时重新排期。可选择隐藏详情。跨设备使用或订阅日历时留意重复提醒。
- **小组件和实时活动**可显示下一节课、当天安排和周课表。启用共享容器后从系统小组件图库添加。支持的 iPhone 可在课前一小时内或上课时从课程详情手动开启锁屏倒计时。显示位置与刷新时机由系统决定。
- **快捷指令**提供「今天的课」「下一节课」「下一场考试」。使用当前设备的本机课表，要求设备通过身份验证。
- **Mac**可在「我的」开关菜单栏课表。在「课表」菜单使用 ⌘T 回到今天、⌘2 查看本周、⌘F 搜索、⌘N 加课和 ⌘R 刷新。
- **分享与导出**支持预览后分享周课表图片或保存 PNG、导出日历文件和成绩 CSV。周课表图片默认隐藏教室，混排时可选择是否包含自建课。日历文件包含已定时间的课程和未来考试。文件导出是一次性快照，服务模式另有可撤销的日历订阅。

## 本机数据和迁移

应用将课表和必要会话保存在本机加密文件中，密钥交给系统钥匙串保管。学校直连使用独立的非持久网页会话。移动教务的临时授权和同学名单仅用于当前会话。主应用只向小组件容器写入课程或考试的显示信息，不写入账号、成绩、座位号、登录凭据和个人备注。小组件、锁屏、通知及共享屏幕仍可能显示课程与地点。

换设备前在「我的 → 备份与恢复」导出加密备份，单独保管密码。备份包含课表、备注、配色、考试与待办，不含登录信息和成绩记录。两种恢复方式用途不同。

- 在欢迎页「导入文件」中打开备份，可恢复为离线课表。
- 先在新设备登录原账号，再从「我的 → 备份与恢复」合并本机记录。应用按学期匹配自建课程、备注和配色，补充待办与自建考试，保留已有记录。

退出前请备份本机内容。清除本机数据、撤销订阅和删除服务器账号是三个独立操作。应用没有自动跨设备同步个人备注、颜色或自建课程。iPhone 和 iPad 的后台刷新受系统调度限制，Mac 在启动和回到前台时检查更新。

## 构建和签名

本项目使用 Swift 6、Xcode 的多平台工程和原生应用图标资源，无第三方 Swift 包。已在 Xcode 27.3 构建。开发时请保留相邻的 `web/src/assets`、`semesters.json`、`examples` 和 Android 脱敏测试样例目录。以下命令从 `apple/` 运行。

```bash
./build.sh mac          # 生成通用 Mac 应用和 ZIP
./build.sh simulator    # 生成 iPhone / iPad 模拟器应用和 ZIP
./build.sh device       # 检查未签名的真机目标
./build.sh source       # 导出可独立打开的工程和离线测试样例
./build.sh all          # 执行以上全部步骤
```

生成物位于 `build/Release/`。Mac 本机包使用独立的 `wiki.nufe.kebiao.mac.local` 标识符和本地签名，未使用 Developer ID 或公证。它提供菜单栏课表，未启用 Mac 小组件共享容器。模拟器包只适用于 Xcode 模拟器。已启动一台模拟器时可运行以下命令。

```bash
xcrun simctl install booted build/Release/Simulator/Kebiao.app
xcrun simctl launch booted wiki.nufe.kebiao.apple
```

### 在自己的 iPhone 或 iPad 上运行

1. 在 Xcode 登录开发者账号，复制 [Config/Local.xcconfig.example](Config/Local.xcconfig.example) 为 `Config/Local.xcconfig`，填写自己的 `DEVELOPMENT_TEAM` 和唯一的 `BUNDLE_PREFIX`。本机配置已加入忽略列表。
2. 选择实际设备，在 `Kebiao` 与 `KebiaoWidgets` 两个目标的 Signing & Capabilities 中核对团队和 App Groups。默认共享组为 `group.$(BUNDLE_PREFIX)`，主应用和扩展应使用同一已授权的组。若团队没有此权限，可按示例取消两行 iOS 本机配置的注释，让应用在关闭共享容器的情况下运行。
3. 在 Xcode 选择 `Kebiao` 方案并运行。要使用 Mac 桌面小组件，配置 Mac 两个目标的共享组后按示例启用 `MAC_CONFIG` 和 `MAC_APP_GROUP`，从 Xcode 构建签名版。

## 验证

```bash
swift test
swift test -c release
xcrun swift-format lint --configuration .swift-format -r Core Kebiao Widgets Tests UITests Package.swift
```

核心测试覆盖导入、时间计算、同课冲突、调课、成绩统计、提醒、导出、隐私筛选、加密存取和 WebKit 登录域名规则。界面测试可在 Xcode 选择 iPhone 或 iPad 模拟器后按 ⌘U。默认测试使用本机示例和独立测试存储。

### 可选的服务联调

使用完整仓库并安装其 Python 依赖。在仓库根目录启动演示服务器。它使用临时数据库、虚构账号和模拟教务数据。

```bash
COOKIE_SECURE=false FORCE_HTTPS=false HOT_RELOAD_WATCH=false .venv/bin/python scripts/demo_server.py
```

在另一个终端进入 `apple/`。将 `SIMULATOR_ID` 设为 `xcrun simctl list devices available` 给出的模拟器标识符。

```bash
NUFE_DEMO_TESTS=1 swift test
xcodebuild -project Kebiao.xcodeproj -scheme Kebiao -configuration Debug \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -parallel-testing-enabled NO NUFE_DEMO_TESTS=1 test
```

服务联调只使用本机 8765 端口，覆盖登录和验证、会话恢复、课表刷新、查询、订阅撤销及演示计划的保存与取消。Debug 构建允许本机 HTTP，Release 要求 HTTPS。不要把真实学校账号或真实订阅链接用于演示测试。

本地测试无法验证实际学校会话、正式证书签名、真机后台调度、灵动岛和真实选课结果。学校接口或策略变动时，以学校正式系统为准。
