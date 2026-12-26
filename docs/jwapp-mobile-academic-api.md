# 南京财经大学移动教务学生端接口

核对日期为 2026-12-26。入口为今日校园 9.9.30 的「服务 → （新）本科生教务」。研究范围是该入口向学生展示的功能、关联网页及课表项目所需的只读接口。各菜单的开放范围可能随用户角色和学期变化。

## 如何阅读

- **实测**表示通过本人已登录的学校会话读取过响应。仅记录字段、类型与汇总数量。
- **页面**表示在今日校园内实际看到入口或结果。
- **声明**表示学校发布的学生端页面包含该调用，未用真实账号执行。写入、已读、收藏、修改偏好等操作均未主动测试。
- 本文使用相对路径。示例中的标识符均为占位符或虚构值。不要把带认证参数的地址、请求头、同学姓名或学号写入文档、日志及测试快照。

## 验证结果与入口

今日校园内打开「（新）本科生教务」后可以直接进入个人教务首页。南财课表也可用同一套学校统一认证会话独立完成访问。线上核验使用了官方 Android 应用和本项目的 Python 读取逻辑。自研 Android 客户端用模拟 HTTP 响应和模拟器测试，未在真机登录。实测仅覆盖一个学生账号和一个学期，其他学期的数据完整度和可见性由教务系统决定。

| 核对项 | 结果 |
| --- | --- |
| 个人课表 | 电脑端同一教学班可有多条周排课记录。按教学班去重，再并入未排课记录，教学班总数和移动端相符 |
| 关联键 | 已排教学班的 ID、教学班号和人数在两端均相符。未发布的教学班也能在电脑端的未排课列表中找到 |
| 本人一门课的名单 | 人数与教务课表相符，每条记录均有姓名、学号和行政班，包含本人。项目返回顺序和学校相同。缺学号的情况用虚构数据测试 |
| 校历与作息 | 当前学期 2026-09-07 至 2027-01-17，共 19 周，周一起算。校历事项成功返回空数组。所查校区为 13 节制，各次课的起止时间均能对齐 |
| 同一教室 | 用本人课表里的教室名称查找，再按教室 ID 查课表。返回多个教学班在该教室的上课安排，包含核对的本人课次 |
| 服务目录 | 全部服务共 6 组、8 项，固定快捷入口共 4 项，去重后 9 项。「我的服务」为空。教室课表另有独立页面 |

### 地址约定

| 标记 | HTTPS 基址 | 用途 |
| --- | --- | --- |
| M | `https://jwapp.nufe.edu.cn/eams-micro-server/api/v1` | 个人课表、同学、教室、开课、学籍、考试、成绩、教材 |
| D | `https://jwapp.nufe.edu.cn/eams-door/api/v1` | 门户、服务目录、待办、校历 |
| E | `https://jwxt.nufe.edu.cn/eams-evaluation-service/api/v1` | 总结性评教页面声明的独立服务，未向该服务转发凭据 |

[移动教务首页](https://jwapp.nufe.edu.cn/uniapp/index.html)的入口脚本为 `index.5f971964.js`。下面记录当时页面引用的入口脚本，便于改版后定位差异。脚本名中的构建指纹会变化，应用代码不依赖这些名称。

| 学生端功能 | 官方页面 | 入口脚本 | 南财课表中的对应功能 |
| --- | --- | --- | --- |
| 课表查询 | [个人课表](https://jwapp.nufe.edu.cn/eams-student-course-table-app/index.html) | `index.5b554b26.js` | 个人课表、学期课程、同班同学 |
| 校历 | [校历](https://jwapp.nufe.edu.cn/eams-school-calendar-app/index.html) | `index.9b4f0b6b.js` | 学期总览中的校历 |
| 空闲教室查询 | [空闲教室](https://jwapp.nufe.edu.cn/eams-room-occupy-app/index.html) | `index.53c3f7a7.js` | 保留原有电脑端空闲查询，新增教室课表 |
| 开课查询 | [开课查询](https://jwapp.nufe.edu.cn/eams-lesson-search-app/index.html) | `index.ab09820b.js` | 全校开课，原有电脑端数据源 |
| 学籍信息查询 | [学籍](https://jwapp.nufe.edu.cn/eams-student-status-app/index.html) | `index.b79cf60f.js` | 学籍卡片，原有数据源 |
| 考试查询 | [考试](https://jwapp.nufe.edu.cn/eams-exam-student-app/index.html) | `index.c5579276.js` | 考试安排，原有数据源 |
| 教材查询 | [教材](https://jwapp.nufe.edu.cn/eams-textbook-student-app/index.html) | `index.c537305b.js` | 教材，原有数据源 |
| 成绩查询 | [成绩](https://jwapp.nufe.edu.cn/eams-student-grade-app/index.html) | `index.ee7c2f9e.js` | 成绩中心，原有数据源。该入口仅在固定快捷入口中出现 |
| 总结性评教 | [评教](https://jwxt.nufe.edu.cn/eams-summation-evaluation-student-app/index.html) | `index.6596f07b.js` | 由学生在学校页面本人办理 |
| 额外页面 | [教室课表](https://jwapp.nufe.edu.cn/eams-room-course-table-app/index.html) | `index.e3fcf88f.js` | 按教室与周次查看课程。该页面未计入上述 9 项 |

## 统一认证与响应约定

1. **页面、实测**。今日校园教务入口指向 `https://jwapp.nufe.edu.cn/eams-door/jwt/cas/login`。独立打开网页时看到的默认 `/cas` 入口本次返回 404，单独密码登录也没有成功。项目直接使用已有的学校统一认证状态，无需运行代理、模拟今日校园客户端或另存移动教务密码。
2. **实测**。请求学校统一认证的 HTTPS 登录页，`service` 指向上述固定回调，回调的 `redirect_uri` 固定为 `https://jwapp.nufe.edu.cn/uniapp/index.html`。学校已登录时返回携带一次性票据的回调地址。只向固定回调发送该请求，检查下一跳的主机、路径和参数，在内存接收 `idToken`，不再请求带凭据的落地地址。登录页、意外重定向、重复参数或缺少令牌均停止。产品路径全程 HTTPS。Web 后端遵循该用户已有的学校 VPN 设置，启用时各跳都使用本人的隧道，VPN 不可用时提示重新登录 VPN。
3. 微应用和校历使用 `Authorization`、`userToken`、`X-Id-Token`。门户目录和待办使用门户格式的 `Authorization` 及 `X-Id-Token`、`X-FORWARD-ID-TOKEN`、`X-Device-Info`、`X-Terminal-Info`。相同 D 基址下的校历与门户调用约定不同。用微应用头读取服务目录曾返回 500，切换到门户约定后返回 200。
4. 统一认证 Cookie 仅限学校认证域。回调和业务请求使用隔离的会话，业务凭据只发往 `jwapp.nufe.edu.cn`。禁用自动跳转。Web 端按用户和登录会话隔离短期凭据，Android 端按本次登录隔离，内存复用上限 30 分钟。学校可提前使其失效。遇到旧凭据失效最多重新换取一次。
5. 微应用常见成功结构为 `{result: 0, message, data}`，服务目录为 `{code, message, data}`。部分门户页面直接读取响应体的业务字段。务必同时检查 HTTP 状态、业务状态和数据类型。不可将 200 的登录页、异常结构或未授权响应当作空记录。

## 个人课表与同班同学

本节默认使用 M。个人课表、学期和作息的一部分调用也出现在教室课表中。

| 方法与路径 | 参数 | 结果和验证 |
| --- | --- | --- |
| GET `/semester/std-semesters` | 无 | 实测，58 个可选学期。不要据此推断学生就读了多少学期 |
| GET `/semester/bizType-semesters` | `bizTypeId`，本科页面取 2 | 声明，按业务类型取学期，开课、成绩、教材共用 |
| GET `/semester/current-semester` | 无 | 实测，M 和 D 下当前学期相同 |
| GET `/semester/current-week/{semesterId}` | 学期 ID | 声明，指定学期的当前周 |
| GET `/system/course-units` | `bizTypeId`、`semesterId`、`campusId` | 实测，节次列表 |
| POST `/system/week-indices-digest` | JSON，`weekIndicesGroupId`、`weekIndices`、`timeTableLayoutAssoc` | 声明，把周次组合转成摘要 |
| GET `/lesson/student/course-table/{semesterId}` | 学期 ID，学校按当前登录人返回 | 实测，教学班数组，包含未发布课程 |
| GET `/lesson/student/class-mates/{lessonId}` | 上一行教学班的 `id` | 实测，有序的学生数组，页面对应「同学」 |
| GET `/superApp-userConfig` | `type`，如 `theme` 或 `language`，部分页面不传 | 声明，读取用户偏好 |
| POST `/superApp-userConfig/save` | 表单，偏好配置 | 声明，写入偏好，未调用 |

**三个不同层次的编号**。教学班的 `id` 关联名单，`code` 是展示的教学班号。`course.id` 与 `course.code` 标识课程目录中的课程。同学记录的 `code` 才是学号。教师编号、行政班编号、课程名称和课程目录 ID 都不能用来定位这个名单。

### 字段与归一化

- 学期含 `id`、`code`、`nameZh`、`nameEn`、`schoolYear`、`startDate`、`endDate`、`weekStartOnSunday`、`countInTerm`、`season`、`weekIndices`、`bizTypes`。
- 教学班含 `id`、`code`、`bizTypeId`、`campus`、`cultivateType`、`course`、`courseType`、`openDepartment`、`remark`、`scheduleState`、`stdCount`、`teacherAssignmentList`、`teacherAssignmentEnList`、`scheduleText`、`scheduleGroups`、`schedules`、`students`、`timeTableLayoutAssoc`、`suggestScheduleWeeksInfo`、`notNeedAttend`。`course` 内有 `id`、`code`、`nameZh`、`nameEn`、`credits`、`periodInfo`。实测教师列表为字符串数组。`stdCount` 是人数，名单从独立接口读。
- `schedules[]` 含 `scheduleGroupId`、`date`、`originalDate`、`weekday`、`weekIndex`、`startUnit`、`endUnit`、`startTime`、`endTime`、`realStartTime`、`realEndTime`、`teacherName`、`teacherNameEn`、`teacherId`、`personId`、`room`、`customPlace`、`state`、`lessonType`、`periods` 等。日期为 ISO 格式，时间可能是无前导零的数值，例如 `820` 表示 08:20。实际和原始日期不同时提示调课。`scheduleState` 为 `unpublish` 的课可能没有课次，仍保留在学期课程里。
- `class-mates` 每项有 `nameZh`、`nameEn`、`code`、`adminclass`、`adminclassEn`。本次 `adminclass` 为字符串。学校还会返回性别、电话、头像标识等字段，项目全部丢弃。页面脚本 `pages-class-list-class-list.f3e45ccc.js` 对 `code` 做搜索，界面未必直接展示这个字段。
- 名单只保留姓名、学号、行政班、原始位置。学号作为字符串保留前导零。**先按学校数组位置从 1 编号，再过滤无效项或执行搜索**。同名学生分列，不排序、不按姓名去重。仅在学号缺失时以「序号」标明原位置。序号只代表这一次学校返回的次序，可能随退选或校方调整变化。

### 如何限制到自己的课

打开名单时，先确认所选学期在本人课表中，再实时读取电脑端 `studentTableVms[0]`，核对 `code` 与本站登录人相同。从 `activities` 和 `lessonSearchVms` 中认定本人教学班，再核对同一学期的移动端个人课表。两个来源都包含该教学班后才会查询名单。即使设备曾上传过同名课表，或者本地留有退选前的课表，也不可仅凭本地课表或传入的教学班号读取名单。全校开课、教室课表和行政班课表不提供同学入口。

名单由登录用户主动打开时读取。关闭后释放页面状态，不进入数据库、后台定时同步、日历订阅、邮件、小组件或导出文件。遇到登录失效或学校尚未发布名单时明确提示，不从站内注册用户拼接名单。

## 校历与节次

下列校历接口使用 D，认证头采用微应用约定。

| 方法与路径 | 参数 | 结果和验证 |
| --- | --- | --- |
| GET `/semester/current-semester` | 无 | 实测，当前学期 |
| GET `/calendar/get-all-semesters` | 无 | 实测，59 条，按 `id` 匹配所选学期 |
| GET `/calendar/get-calendar-event` | `semesterId` | 实测，所查学期为空数组。页面声明非空事件含 `nameZh`、`startDate`、`endDate`，非空展示用模拟数据验证 |
| GET `/calendar/get-campus-layout-table` | `semesterId` | 声明，校区作息表 |
| GET `/calendar/get-current-teach-week` | 无 | 声明，当前教学周 |
| GET `/calendar/get-enable-semesters` | 无 | 声明，已启用学期 |
| GET `/superApp-userConfig` | `type` | 声明，校历页面读取偏好 |

校历按 `weekIndices` 的长度生成周次，结合 `startDate`、`endDate` 与 `weekStartOnSunday` 裁剪首尾周。个人课表使用电脑端的第一周周一定位日期。两个接口的可选学期数量不同，应按学期 ID 关联。

M 的 `/system/course-units` 实测字段有 `indexNo`、`nameZh`、`nameEn`、`name`、`timeTableLayoutAssoc`、`startTime`、`endTime`、`dayPart`、`color`、`changeStartTime`、`changeEndTime`、`segmentIndex`。下表仅对应本次所查的业务类型、校区和学期，优先使用课次自带的节次与时间。

| 节次 | 时间 | 节次 | 时间 | 节次 | 时间 |
| --- | --- | --- | --- | --- | --- |
| 1 | 08:20–09:00 | 6 | 13:30–14:10 | 11 | 18:30–19:10 |
| 2 | 09:05–09:45 | 7 | 14:15–14:55 | 12 | 19:20–20:00 |
| 3 | 10:00–10:40 | 8 | 15:10–15:50 | 13 | 20:10–20:50 |
| 4 | 10:45–11:25 | 9 | 15:55–16:35 | | |
| 5 | 11:35–12:15 | 10 | 16:45–17:25 | | |

## 教室与开课

### 教室课表

使用 M。该页面还共用前文的学期、当前周、作息、周次摘要和偏好接口。

| 方法与路径 | 参数或关联字段 | 结果和验证 |
| --- | --- | --- |
| GET `/lesson/room/getCampuses` | 无 | 声明，校区 |
| GET `/lesson/room/get-buildings-by-campus/{campusId}` | 校区 ID | 声明，教学楼 |
| GET `/lesson/room/getRoomTypes` | 无 | 声明，教室类型 |
| GET `/lesson/room/getBizTypeAssocs` | 无 | 声明，业务类型 |
| GET `/lesson/room/searchRooms` | `semesterAssoc`、`name`、`queryPage__`，如 `1,30` | 实测，分页的教室列表 |
| GET `/lesson/room/semester/{semesterId}/getCourseTableData/{roomId}` | 学期和教室 ID | 声明，页面从结果读取 `timeTableLayoutId` |
| GET `/lesson/room/getTimetableLayout/{timeTableLayoutId}` | 作息模板 ID | 声明，布局信息 |
| GET `/lesson/room/getLessons` | `semesterAssoc`、`roomAssoc` | 实测，教学班及其 `schedules[]` |

`searchRooms` 还声明可传 `occupied`、`campus`、`building`、`floor`、`roomType`、`seatsForLessonLowerLimit`、`seatsForLessonUpperLimit`、`virtual`、`bizTypeAssoc`。实测解包后有 `data[]`、`_page_` 和 `_sorts_`。分页含 `currentPage`、`rowsInPage`、`rowsPerPage`、`totalRows`、`totalPages`。教室取 `id`、`nameZh`、`building.nameZh`、`building.campus.nameZh`、`seatsForLesson`。

`getLessons` 可能包含同一教学班在其他地点的课次。项目逐条检查 `schedules[].room.id`，仅保留目标教室的课次，按 `weekIndex` 和 `weekday` 放入周表。没有排课不代表允许自习，临时借用等情况应查看占用查询。

### 空闲与占用

使用 M。空闲教室与教室课表使用不同的参数名称。

| 方法与路径 | 参数 | 结果和验证 |
| --- | --- | --- |
| GET `/room/current-semester` | 无 | 声明，当前学期和季节 |
| GET `/room/place/campus` | 无 | 声明，校区 |
| GET `/room/place/building` | `campusAssoc` | 声明，教学楼 |
| GET `/room/place/roomTypes` | 无 | 声明，教室类型 |
| GET `/room/place/floors` | 无 | 声明，楼层 |
| GET `/room/system/course-units` | 无 | 声明，节次 |
| GET `/room/system/course-units-all` | 无 | 声明，页面按业务类型、校区、季节取节次 |
| POST `/room/place/rooms` | `currentPage`、`pageSize`、`campusAssoc`、`buildingIds`、`roomTypeIds`、`floors`、`minSeat`、`maxSeat`、`date` | 声明，默认第 1 页、每页 30 条，`data[]` 中有 `campusId` 和 `roomOccupationInfoVms`，`_page_` 含总数和页数 |
| POST `/room/place/room-occupancy` | 页面传入同组筛选对象 | 声明，按条件查询占用 |
| GET `/room/place/room-occupancy-info` | `roomId`、`startLocalTime`、`endLocalTime`、`date` | 实测，本人课程对应时段返回 1 条占用 |

占用详情可见 `id`、`activityId`、`roomName`、`date`、`startTime`、`endTime`、`startTimeString`、`endTimeString`、`activityType`、`activityName`、`week`、`unitStart`、`unitEnd`、`weekDay`、`teacherName`。项目不展示原始借用记录，避免暴露与本人课程无关的借用详情。

### 开课查询

使用 M，学期选项来自 `/semester/bizType-semesters`。

| 方法与路径 | 参数 | 结果和验证 |
| --- | --- | --- |
| GET `/lesson-search` | `term`、`semesterAssoc`、`queryPage__` | 声明，页面读取 `data` 和 `currentSemester` |
| GET `/lesson-search/info` | `lessonId` | 实测，仅查本人的一个教学班。含 `model`、`lessonHasSchedule`、`showAdminclassInfo`、`THEORY`、`PRACTICE` 等 |
| GET `/lesson-search/getCourseTypes` | 无 | 声明，课程类别 |
| GET `/lesson-search/getCoursePropertys` | 无 | 声明，课程性质，保留校方原拼写 |
| GET `/lesson-search/getCampus` | 无 | 声明，校区 |

筛选抽屉还传 `courseTypeAssoc`、`coursePropertyAssoc`、`weekIndexs`、`creditsGte`、`creditsLte`、`scheduleWeekGte`、`scheduleWeekLte`、`courseIndexs`、`campusAssoc`。开课查询的教学班不一定属于登录人，不能作为名单授权依据。

## 门户、待办与通知

本节使用 D 和门户请求头。`protal`、`contifications` 等拼写来自页面。目录和通知的共享脚本为 `pages-allServices-allServices~pages-tab-main-main.6c65cb96.js`，待办页面为 `pages-dealtWith-dealtWith.f157b0e4.js`。表中“写入”也包括以 GET 发起的已读、确认或删除操作。

| 方法与路径 | 页面参数和语义 | 验证 |
| --- | --- | --- |
| GET `/service/list-app` | `keyWord` 可为空，`data[]` 按 `label` 分组，组内 `items[]` | 实测 |
| GET `/service/myServices/tea-std-list` | 无，固定快捷入口为成绩、课表、考试和空闲教室 | 实测 |
| GET `/service/myServices/list` | 无，个人添加的服务 | 实测 |
| GET `/service/label/list` | 无，服务分类 | 声明 |
| POST `/service/myServicesSave` | JSON，保存个人服务和顺序 | 声明，写入 |
| GET `/todo/getTodos` | 无，页面读取 `todoCount` 和 `todos[]`，每项含 `item`、`todoCount`、`icon`、`appUrl` | 声明，项目用模拟数据验证 |
| GET `/protal-notice/get-notices` | 无，页面读取 `noticeShowVms`、`alertNotices`，部分项目有 `forceConfirm` | 声明 |
| GET `/protal-notice/update-notice-state` | `noticeAssocs`，单个 ID 或 ID 列表 | 声明，写入 |
| GET `/protal-message/get-notifications` | `queryPage__`、`read`、`model`，分页通知 | 声明 |
| GET `/protal-message/get-new-contifications` | 新消息查询 | 声明 |
| GET `/protal-message/getConfigs` | 消息配置，脚本字面量末尾带空格 | 声明 |
| GET `/protal-message/update-notification-state` | `ids`，修改通知状态 | 声明，写入 |
| GET `/protal-schedule/getSchedules` | `date` 为 `YYYY-MM`，按月取日程 | 声明 |
| GET `/protal-schedule/getScheduleById` | `id`，日程详情 | 声明 |
| POST `/protal-schedule/saveSchedule` | 新增日程 | 声明，写入 |
| POST `/protal-schedule/updateSchedule` | JSON，更新日程 | 声明，写入 |
| GET `/protal-schedule/deleteSchedule` | `id`，删除日程 | 声明，写入 |
| GET `/portal/home/user-info` | 无，个人首页 | 声明 |
| PUT `/user/info/portrait` | JSON，更新头像 | 声明，写入 |
| GET `/superApp-userConfig`、POST `/superApp-userConfig/save` | 读取或保存语言、主题等偏好 | 声明，POST 写入 |

服务条目包含 `id`、`nameZh`、`nameEn`、`fixedSort`、`fixedServiceNameZh`、`fixedServiceNameEn`、`permCode`、`iconUrl`、`haveGuide`、`serviceUrl`、`collect`、`recommend`。目录不会列出全部快捷入口，合并时要检查 `serviceUrl`。项目的待办仅显示名称和正整数数量，忽略跳转地址，不代办、不自动确认通知。

同一个门户脚本还保留旧式 `/eams-door/v1/service/` 路径。GET `collectTop`、`hot/list`、`lastUse/list` 以及 POST `list`（`pageNo`、`pageSize`、`list`）是目录调用，GET `collectCancelService`（`id`、`type`）会修改收藏。仅见声明，当前实现使用上表的目录约定。本清单不涵盖通用门户框架里的其他学校模板、账号管理、教师端功能和未展示给学生的后台接口。

## 其他学生服务

以下均为**页面声明**，未使用真实账号读取对应的个人资料、成绩、教材或考试记录。不将页面代码推断的字段当作线上实测结果。除注明 E 的评教外，均在 M 下。各模块可能先读取语言或主题配置。

### 考试、成绩和教材

| 方法与路径 | 参数和页面使用的内容 |
| --- | --- |
| GET `/exam/student/exam` | 无，页面按考试列表展示 `dateStr`、`weekDay`、`startTimeStr`、`endTimeStr` 等 |
| GET `/grade/student/grades` | 无，页面在本地按 `semesterCode` 筛选，使用 `courseCode`、`credits`、`gradeDisplayShowStatus`、`lesson.courseType`、`lesson.courseProperty` 等 |
| GET `/grade/cultivateTypes` | 无，培养类型 |
| GET `/textbook/student/search` | `semesterId`，教材含 `textbook.isbn`、`author`、`publishingHouse`、`edition`，另有 `count` 和 `receiveCount` |
| GET `/basecodes` | `baseCodeClass` 为培养类型类名，`enabled=true`，教材页用于显示培养类型 |

成绩、教材页共用 `/semester/bizType-semesters?bizTypeId=2`。成绩页也调用 `/semester/current-semester`。不要因能看到入口就假定所有成绩项对当前学生可见。

### 学籍

学籍页按当前登录人查询，脚本中以下调用均为 GET，无需指定他人的学号。

| 路径 | 页面用途 |
| --- | --- |
| `/student/base-info` | 学籍基本信息 |
| `/student/recruit-info` | 招生录取信息 |
| `/student/register-info` | 注册信息 |
| `/student/graduate-info` | 毕业信息 |
| `/student/degree-info` | 学位信息 |
| `/student/pre-degree-info` | 前置学历信息 |
| `/student/aboard-info` | 来华留学生学籍、培养类型等信息 |
| `/student/alteration-info` | 学籍异动 |
| `/student/avatar` | 本人头像 |
| `/student/cultivateTypes` | 培养类型 |

### 总结性评教

此处使用 E。下表将较长的前缀 `/for-student/student-summation-forstudent` 简写为 `F`。评教服务域名、业务状态和提交约定独立，未接入自动办理。

| 方法与路径 | 页面参数或用途 |
| --- | --- |
| GET `/common/drop-down/stu_semester` | 学期下拉列表 |
| GET `/common/semester/search` | `id`，学期检索 |
| GET `/common/semester/getCurrentSemester` | 当前学期 |
| GET `F/search` | `semesterId`、`evaluated`，评教任务 |
| GET `F/result/search` | 按学期取评教结果 |
| GET `F/info/{id}` | 任务详情 |
| GET `F/search-questionnaire/{id}` | 问卷内容 |
| GET `F/questionnaire-res/{resId}` | 问卷结果 |
| GET `/common/file-info/preview-url/{uuid}` | 附件预览 |
| GET `/common/file-download/file-info/download/{accessUrl}/image` | 附件图像 |
| POST `/questionnaire/app/test-badword` | `idc_` 时间参数和待检查文本，向校方发送输入内容 |
| POST `F/submit` | 提交问卷，写入操作，未执行 |

## 项目接口与维护

网页通过以下登录后只读的 GET 接口访问。响应禁止缓存，前端不接收学校凭据。Android 端使用本机学校会话直连，采用相同的字段筛选、验证和展示规则。

| 南财课表路径 | 参数 | 输出 |
| --- | --- | --- |
| `/api/lessons/{lesson_id}/classmates` | `semester_id` | `classmates[]` 每项只有 `name`、`student_code`、`position`、`adminclass`，学号缺失时为 `null` |
| `/api/academic/courses` | `semester_id` | `courses[]`，含 `lesson_id`、`name`、`code`、`course_type`、`credits`、`student_count`、`teachers`、`unpublished`、`meetings[]` |
| `/api/academic/calendar` | `semester_id` | `start`、`end`、`weeks`、`sunday_first`、`events[]`，事件含 `name`、`start`、`end` |
| `/api/academic/todos` | 无，不按学期 | `todos[]`，每项只有 `name` 与 `count` |
| `/api/rooms/search` | `semester_id`、`q`、`page`，每页 30 条 | `rooms[]` 含 `id`、`name`、`building`、`campus`、`seats`，`has_more` 指示下一页 |
| `/api/rooms/{room_id}/timetable` | `semester_id` | `activities[]`、`week_indices`、`current_week`，和行政班周表共用展示组件 |

**名单查询的等待与续期**

网页对名单请求单独设置 75 秒等待上限。服务端先请求电脑端的当前选课记录，再向移动端核对教学班并读取名单。电脑端跳回登录页时，服务端只在本次连接上用已有统一认证会话续期一次，随后重新请求原学期的课表。此步骤不读取已保存的密码，不覆盖后台同步的登录状态。续期后仍需校验本人学号和选课关系。校验失败即停止，不使用缓存的名单或旧选课记录。

**排查顺序**

1. 本站返回 401 时需要登录本站。428 表示学校统一认证已过期，页面保留当前状态并引导重新登录。403 可能表示当前学校账号不匹配、教务会话需要刷新或未开放此服务。不要通过换教学班号重试。
2. 名单 404 时先同步所选学期的个人课表，再确认教务系统中仍然选中该课。检查所用编号为教学班主键。无排课课程也应核对 `lessonSearchVms`。人数和返回行数不同应以学校实际可见名单为准。
3. 校历为空时区分未找到学期和 `events=[]`。教室排课为空时检查目标教室 ID、分页、周次和调课地点。处理学校异常时只记录状态码、字段类型和聚合计数，不记录响应正文及含查询参数的认证地址。
4. 校方改版后先比较上述官方页面和入口脚本，再用虚构数据更新契约测试。任何新增的写操作要与只读流程分开审查。不要批量遍历学生、教学班或学校全站路径。

### 代码与离线复核

- 后端的[认证与请求](../app/academic_ops/mobile.py)、[数据清洗](../app/academic_ops/parsers.py)、[本人课表核验](../app/academic.py)和[路由](../app/routers/academic.py)。
- 网页的[同班同学](../web/src/pages/schedule/Classmates.tsx)、[学期总览](../web/src/pages/schedule/SemesterDialog.tsx)、[教室课表](../web/src/pages/academic/RoomTimetable.tsx)。
- Android 的[移动教务客户端](../android/app/src/main/java/wiki/nufe/kebiao/data/MobileAcademicClient.kt)、[课程与校历](../android/app/src/main/java/wiki/nufe/kebiao/data/SemesterAcademic.kt)及[本人课表核验](../android/app/src/main/java/wiki/nufe/kebiao/data/AcademicClient.kt)。
- 电脑端的[教务课表](../app/jwxt.py)提供教学班编号、排课与人数。向移动端查名单前，用同学期电脑端的最新数据核对账号和选课关系。已缓存的移动凭据中途过期时，会从电脑端开始重新核对两个来源。

以下命令使用测试夹具和[演示数据](../scripts/demo_academic.py)，无需输入学校账号。Android 仪器测试需连接测试设备或模拟器。

```bash
python -m pytest -q tests/test_mobile_academic.py tests/test_academic.py tests/test_api.py
npm run check
npm run test:e2e
npm run test:demo
(cd android && ./gradlew testDebugUnitTest connectedDebugAndroidTest)
```
