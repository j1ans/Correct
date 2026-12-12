# Correct

在 Apple Music 里按歌曲语言显示歌名、歌手和专辑名。即使 Apple ID 在日区，也能把同一位歌手的「ラナ・デル・レイ」和「Lana Del Rey」统一为英文。日语歌曲可以保留「東京事変」和「群青日和」。

Correct 只改变音乐 App 中的显示和本地搜索，不会修改 Apple ID 地区、云端资料库或音频文件。可以与 [TransLyric](https://github.com/j1ans/TransLyric) 一起使用，也可以单独安装。

## 安装

1. 在 Sileo 中添加 [rick’s repo](https://repo.xpwn.cn/)。
2. 搜索并安装 **Correct**。使用与越狱环境匹配的 rootful、rootless 或 RootHide 版本。
3. 安装或升级时，已打开的设置会自动退出一次。打开「设置 → Correct」，选择需要校正的项目。返回音乐后，当前页面会自动更新。

需要 iOS 16.0 或更高版本、PreferenceLoader 和兼容的插件加载环境。已在 iPhone 15 Pro、iOS 17.3.1 的 rootless 环境测试。其他系统版本的 Music 内部接口可能不同。

## 名称来源顺序

歌名、歌手和专辑名各有独立开关。每种语言都有独立的地区列表，拖动右侧手柄即可排序。Correct 从上往下寻找可用版本，遇到「保留原名」就停止。灰色地区不会作为显示来源。

| 语言 | 默认顺序 |
| --- | --- |
| 日语 | 日本 |
| 英语 | 美国 → 中国香港 |
| 粤语 | 中国香港 → 中国大陆 → 中国台湾 |
| 普通话 | 中国大陆 → 中国台湾 → 中国香港 |
| 韩语 | 中国大陆 → 韩国 |
| 其他 | 保留原名 |

喜欢简体粤语歌名时，把「中国大陆」拖到「中国香港」上方。例如《電燈膽》和鄧麗欣会显示为《电灯胆》和邓丽欣。要保留某种语言的原始显示，把「保留原名」拖到首位。

## 歌单与搜索

- 打开歌单时分批预载，按 Apple Music 目录编号去重。同一歌手、专辑的查询结果可跨歌曲复用。
- 缓存命中时直接显示校正名称。首次加载时先显示原名，查到结果后原地更新。切歌和更改偏好后会重新核对可见名称，滚动列表不会阻止其他页面刷新。
- 歌单、搜索结果、歌手和专辑页、播放队列、迷你播放器、完整播放器及长按预览共用同一套名称。遇到同名但无法区分的记录时保留原文。
- 合作曲会分别核对主唱和嘉宾。例如《Bon Appétit (feat. ミーゴス)》可以显示为《Bon Appétit (feat. Migos)》。当目标地区只提供主唱名时，保留其余署名，按已有别名逐个更正。
- 资料库搜索支持简繁转换和已缓存的完整别名。播放列表还会在当前列表的曲目里匹配地区名称。例如输入「邓」可以找到艺人名为「鄧麗欣」的歌。在线曲库搜索仍由 Apple Music 处理。
- 每次复用都会更新本地记录的最后使用时间。连续 14 天没有使用的记录才会清理。某地区没有结果时会短暂缓存，网络错误会稍后重试。

## 匹配与隐私

Correct 利用 Music 已经读取的歌词语言、目录曲风和文字特征判断语言。遇到标为英文但多数主唱行都含有日文假名的歌曲，会根据正文校正判断。译文、音译和和声不参与判断。没有逐曲语言信息、跨语种合唱或曲风标注不准确时，判断可能出错。日区限定发行版在国际区缺少相同编号时，会尝试按同一歌手的发行日期、碟号、曲序、时长和专辑信息核对。无法确认时保留原名。

目录查询直接发往 Apple，只使用公开的目录编号和地区参数。搜索词留在设备上。插件不需要自建翻译服务器，也不上传歌词或 Apple ID 凭据。

## 构建

需要 macOS、Xcode 命令行工具、[RootHide Theos](https://github.com/roothide/theos) 和 iPhoneOS 16.5 SDK。将环境变量 `THEOS` 指向本地工具链。

```sh
xcrun clang -fobjc-arc -fblocks -Wall -Werror -framework Foundation \
  CRCatalog.m CRNames.m Tests/CorrectTests.m -o /tmp/correct-tests
/tmp/correct-tests
xcrun swiftc -O CRHeader.swift Tests/HeaderTests.swift -o /tmp/header-tests
/tmp/header-tests
make package THEOS_PACKAGE_SCHEME=rootless FINALPACKAGE=1
```

将 `THEOS_PACKAGE_SCHEME` 改为 `roothide` 构建 RootHide 版本，留空构建 rootful 版本。切换方案前运行相同参数的 `make clean`。

[GitHub Actions](https://github.com/j1ans/Correct/actions) 运行测试并生成三个 deb。推送到 `main` 后，发布任务把软件包上传到软件源，随后核对公开索引和下载文件的 SHA-256。
