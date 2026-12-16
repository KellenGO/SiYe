# 四野 iOS 1.0

四野可以在 iPhone 和 iPad 上独立搜索、阅读和整理收藏。最低系统版本为 **iOS 或 iPadOS 27.0**。使用时无需启动桌面端。网络请求由手机发往所选平台，离线时仍可查看已经保存的标题、摘要和备注。

## 已经拿到 IPA

1. 选择 `SiYe-iOS-unsigned.ipa`。它是 arm64 真机包，安装前需要自行签名。另一个带有 `simulator` 的压缩包仅供 Mac 模拟器使用。
2. 核对同目录下的 `.sha256` 文件。在 Windows PowerShell 中运行下面的命令，比较输出与文件中的 64 位摘要。签名会改变文件，先校验原包。
3. 用自己的证书和[匹配的描述文件](https://developer.apple.com/help/account/provisioning-profiles/create-a-development-provisioning-profile/)在惯用的签名工具中签署 IPA。工程默认标识为 `com.kellengo.siye`。如因签名需要更换标识，请记住实际使用的值。今后覆盖安装时尽量沿用相同的团队和标识。换签、换机、卸载或切换标识前先导出收藏备份。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\SiYe-iOS-unsigned.ipa
Get-Content -LiteralPath .\SiYe-iOS-unsigned.ipa.sha256
```

## 第一次使用

- 阅读使用须知和项目许可证。同意后首页才请求公开热榜。关闭记录可在「设置 → 本机记录」中分别控制。
- 首页默认选中 B站和知乎，点平台图标切换搜索范围。点榜单中的热词会按当前选择搜索。热榜显示哪个平台和搜索范围相互独立。
- 结果按平台陆续出现。点平台名只看该来源，再点取消。筛选里的包含词须全部命中，命中任一排除词即隐藏。默认显示封面和标题，点卡片右下角的时钟就能加入或移出稍后再看。也可切换成列表，系统辅助大字号下自动使用列表。
- 需要登录或验证时，在「账号」打开对应平台的官方网页自行完成。返回后可单独重试失败的平台。网页改版、网络或账号权限都可能影响结果。
- 点封面或标题进入浏览页。多图笔记可左右滑动，点图片后可以双击或双指缩放。文章可调字号。底部可收藏、稍后再看、分享或看评论。点右上角的省略号查看详情，已保存的内容还可整理收藏夹、修改备注。
- B站视频在四野内加载[官方播放器](https://player.bilibili.com/)，点播放后观看。其他平台视频和知乎问题页在四野内加载官方网页。遇到播放限制可从底部罗盘查看原文。登录、清晰度和播放权限由平台控制。
- 点气泡展开评论，向上拉可放大面板。B站视频和知乎回答、文章按平台返回的分页继续读取。小红书、抖音只展示网页已经加载且能确认属于当前内容的评论。四野内的评论面板仅供查看。
- 星标和稍后再看互相独立。取消收藏时会移除收藏夹归属。如果仍标为稍后再看，备注也会保留。
- 「收藏 → 导出备份」生成 JSON，包含收藏、稍后再看、收藏夹及备注。导入合并时保留本机已有的非空备注。备份不含网页会话、搜索和浏览记录，也不包含完整正文或图片文件。备份是可读文本，请妥善保管。
- 「账号 → 清除网页登录数据」会清除网页会话、当前搜索结果、阅读与图片缓存，以及本机资料里的临时访问参数。原有收藏、历史和备注保留。部分内容可能需要重新登录或搜索。

## 从源码打包

以下命令从源码根目录运行。使用带 iOS 27 或更高版本 SDK 的 Xcode。模拟器测试还需要安装 iOS 27 或更高版本的 iPhone 模拟器。默认不需要证书，工程只引用随源码提供的 `SiYeCore` 包。

```bash
python3 ios/scripts/validate_project.py --require-swift
swift test --package-path ios/SiYeCore
bash ios/scripts/ios.sh test
bash ios/scripts/ios.sh package
bash ios/scripts/ios.sh ui
```

只需打真机包时可单独运行 `package`。脚本在 `ios/build/` 输出 IPA 和校验值。重复运行会在新包通过校验后替换同名文件。`test` 运行应用单测并生成 Release 模拟器包。`ui` 用 Debug 独立样本运行界面测试。需要指定模拟器时，把设备 UDID 设为环境变量 `SIYE_SIMULATOR_ID`。

也可用 Xcode 打开 `ios/SiYe.xcodeproj`，选择共享方案 `SiYe`。在真机上直接调试时，为应用目标设置自己的开发团队和可用的 Bundle ID。若修改默认标识再运行脚本，需要同步检查脚本中的包名。

## 只有 Windows

安装 Swift 6 和 Python 3.10 或更高版本后，在 PowerShell 运行以下检查。Windows 可验证核心库、工程资源、Swift 语法及现成的未签名 IPA。编译 SwiftUI 与运行 iOS 模拟器需要 Mac。

```powershell
python -X utf8 ios/scripts/validate_project.py --require-swift
swift test --package-path ios/SiYeCore -c release
python -X utf8 ios/scripts/verify_ipa.py .\SiYe-iOS-unsigned.ipa
```

在有对应权限的仓库里，也可从 GitHub Actions 选择 **iOS Client → Run workflow**，确认目标分支。选择 `all` 完成核心测试、应用测试、打包和界面验收。`build` 略过界面验收，`ui` 只做核心和界面验证。在本次运行的 Artifacts 中下载 `siye-ios`，解压后再签名。界面截图在 `siye-ios-screenshots`，其中的示例内容由离线测试提供。

更多实现细节见[客户端说明](../docs/features/ios-client.md)。使用范围见[项目许可证](../LICENSE)。
