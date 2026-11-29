# CarWithin iOS 更新协议

从 1.0.6（24）起，CarWithin 在前台空闲时检查 `zzwh12/CarWithin` 的最新正式版，也可从「设置 → 关于 → 检查更新」立即检查。「版本记录」仅在打开时读取本分支的发布列表。

清单格式沿用原项目的 1.0.1。准备正式版本时先更新 `App/Info.plist`，再从同一份源码打包并生成清单。各正式发布使用全局递增的构建号，同一轮重打包沿用该构建号。

## 发现与比较

读取 `https://api.github.com/repos/zzwh12/CarWithin/releases/latest`。仅接受正式发布的数字标签，支持可选的 `v` 前缀。若有 `ios-update.json`，每次检查都会读取并校验该附件。自动检查成功后间隔 24 小时，失败后 15 分钟可重试。等待连接、投屏和后台期间暂停自动检查。

有清单时用整数 `build` 与本机 `CFBundleVersion` 比较。`version` 须与 Release 的数字版本一致，`releaseTag` 须与实际标签完全一致。仅有标签的发布（例如本分支的 1.0.5）按各段数字与本机展示版本比较。仅在远端更新时提示，跳过提醒分别按构建号或标签版本记录。

不以运行时 Bundle ID 作为更新身份，避免合法自签改 Bundle ID 后无法检查。产品固定为 `CarWithin`，平台固定为 `ios`。

## JSON 与文件校验

附件名称为 `ios-update.json`，UTF-8，最大 128 KiB。字段：`schemaVersion`（1）、`product`、`platform`、`version`、`build`、`minimumOSVersion`、`releaseTag`、`ipaName`、`size`、`sha256`、`notes`。

`notes` 保存简短更新说明。App 默认显示该说明，完整 Release 正文通过展开入口查看。JSON 中的标签、IPA 文件名、大小、SHA-256 与 Release 附件必须一致。下载包沿用文件格式、大小和 SHA-256 校验；最低系统不满足时显示要求并禁用该版本下载入口。

发布中已有清单但附件地址、内容或 IPA 校验信息无效时，检查报错。历史记录直接显示各版发布正文。

## 生成与发布

从最终对外发布的 IPA 生成清单。下面使用本分支的数字标签。

```sh
python3 Tools/make_ios_update.py /absolute/path/CarWithin-1.0.6-unsigned.ipa --tag 1.0.6 \
  --notes /absolute/path/update-notes.md --output /absolute/path/ios-update.json
```

发布时将 IPA 与 JSON 放在同一个正式 Release，并设置为 Latest。`--tag` 可指定 `1.0.6` 或 `v1.0.6`，省略时生成带 `v` 前缀的标签。

## 检查次数

开发者查看该 JSON 附件的 GitHub `download_count`，作为各版本清单请求量的近似参考。它不是精确检查成功次数或独立用户数：人工下载、重试、缓存、网络失败、计数延迟和测试都会影响结果；在请求 JSON 前失败的检查不会计入。各 Release 的清单分别计数，跨版本汇总需相加。删除并重新上传附件可能重置计数。客户端不包含 GitHub 管理令牌，不上传设备标识。

## 原项目的历史发布记录

2026-11-18 经用户授权，已向公开 Latest v1.0.0（11）补上传 ios-update.json。按原 IPA 核对最低 iOS 16.4、大小 1,789,882 字节及 SHA-256；通过当前解析器、下载校验和构建 12 不提示降级的检查。上传后回读一致，原 IPA、正文、标签、发布日期及 Latest 未变。v0.2 暂未补充。

用户确认历史详情继续显示 Release Markdown，不接入逐条 JSON 详情读取。此方案作为后续跨项目版本记录文案的默认值；Ninebot Pro iOS 当前先显示 JSON notes、展开显示完整 Markdown，保留现状，不因规范更新立即迁移。减少的是文案展示的额外网络请求，更新发现与安装包校验仍按各项目协议执行。当前版本检查页面仍按现有实现优先显示 JSON notes，历史页面显示正文，两者不混同。本轮未修改应用代码。CarWithin 与 Ninebot Pro iOS 的检查和 App 内版本记录均排除草稿、预发布；GitHub 网页仍可访问它们。

## 英文更新说明（2026-11-24）

清单新增可选字符串 `notesEn`，`schemaVersion` 继续为 1。`notes` 仍为非空中文说明，旧客户端忽略新增字段。新版 App 根据当前 App 语言选择说明：英文优先使用非空 `notesEn`，缺失或空白回退 `notes`；中文始终使用 `notes`。不改变构建号比较与附件校验。

生成时可追加 `--notes-en /absolute/path/update-notes.en.md`；未指定时不输出该字段。GitHub Release 正文保持中文。历史页面及展开的完整发布说明仍直接显示原始 Release Markdown，不额外下载各版本 JSON。

## 独立分支的更新与版本记录回归检查

在 macOS 上运行以下命令。模拟响应用于核对更新判断、清单校验、重试与提醒间隔，以及历史列表的过滤和分页请求。

```sh
xcrun swiftc -parse-as-library Sources/TDSCarKitCore/Localization.swift App/AppReleaseService.swift Tools/UpdateSmoke.swift -o /tmp/carwithin-release-history-smoke
/tmp/carwithin-release-history-smoke
```
