# 刘海，活了 · Boring Notch 自改版

让 MacBook 的刘海跟着天气、音乐和日程变化。没事的时候，它就安安静静地待着。

这是个人自改版，改自开源项目 [Boring Notch](https://github.com/TheBoredTeam/boring.notch)，不是官方版本，和原团队没有从属关系。使用中遇到问题请在本仓库反馈，不要去打扰官方。

*An unofficial personal fork of [Boring Notch](https://github.com/TheBoredTeam/boring.notch). The interface is mainly in Simplified Chinese.*

## 它能做什么

**没事的时候**
- 刘海里有一小团星尘，跟着当地天气变成晴、阴、雨、雪、雾、雷暴，夜里是月亮。
- 切到全屏时，内容化成细尘散开；切回来再聚拢。

**听歌、看视频**
- 歌名完整显示，歌词逐句跟着走。
- 进度条有七种样子：恒星、流光、月相、琴弦、墨迹、刻度、简洁，颜色跟着封面走。
- 在刘海里暂停，播放器会一直留着，收起再翻开才换成日历。

**日程和提醒事项**
- 日程到点在刘海下弹出；写了地点或带会议链接的，提前 10 分钟再多弹一次。
- 提醒事项到点弹出，点圆圈勾掉；两指左右滑，可以推迟 5、10 或 20 分钟。
- 人不在电脑前时，提醒事项会等你回来再弹。

**其他**
- 倒计时：按 ⌃⇧T 打开，← → 选时间，回车开始。
- 用刘海代替系统的音量和亮度提示，有五种样子。
- 暂存区：文件拖进刘海先放着，可以隔空投送；拖到右边就从暂存区删掉，原文件不动。

**可以自己调的**
- 设置最下面有一栏「更多调整」：提醒停留多久、提前多久、推迟的档位、星尘多久收起等，也能单独关掉星尘、日历、歌词和暂存区。

**跟原版比，去掉了**镜子、电池提示、系统通知、紧凑模式、自动更新和一部分细节设置。需要这些功能的话，请用[原版](https://github.com/TheBoredTeam/boring.notch)。

## 下载安装

需要 Apple 芯片（M 系列）的 Mac，macOS 14 或更新版本。目前只在一台带刘海的 MacBook、macOS 27 上用过，其他环境没有测试。

> 安装包还在测试，暂时没放出来。现在想用的话，可以先[自己编译](#自己编译)。放出来以后按下面的步骤装。

1. 在 [Releases](https://github.com/guxinideng/boring.notch/releases) 下载压缩包并解压。
2. 把 Boring Notch 拖进「应用程序」文件夹。它和原版用同一个名字，装了会替换原版。
3. 软件没有经过苹果公证，第一次打开会被拦下。到「系统设置 › 隐私与安全性」最下面点「仍要打开」。

如果还是打不开，先确认文件是从本仓库下载的，再在终端运行：

```bash
xattr -dr com.apple.quarantine "/Applications/Boring Notch.app"
```

想改设置时，再打开一次 Boring Notch 就会出现设置窗口。它不会自动更新，要自己回来下载新版。

## 权限和联网

权限都可以不给，只是对应的功能用不了。

| 权限 | 用来做什么 |
|---|---|
| 日历、提醒事项 | 显示日程，到点提醒 |
| 定位 | 查当地天气和日出日落 |
| 辅助功能 | 接管音量和亮度提示，避开菜单栏图标 |
| 音频录制（可选） | 让声波跟着音乐动，声音不会录下来 |
| 控制音乐软件 | 读取和控制 Apple Music、Spotify |

软件会连这几个地方：
- **[Open-Meteo](https://open-meteo.com)**：查天气，只发送保留两位小数的经纬度，误差大约一公里。
- **[LRCLIB](https://lrclib.net)**：查歌词，会发送歌名和歌手。
- **苹果 iTunes 搜索**：Apple Music 没给封面时用来找封面，会发送歌手和专辑名或歌名。

日程和提醒事项的内容只在本机使用，不会发到网上。

## Chrome 扩展（可选）

想更准地读取和控制网页里的播放，可以装上源码里 `chrome-extension` 文件夹的扩展：打开 `chrome://extensions`，开启「开发者模式」，点「加载已解压的扩展程序」，选这个文件夹。

它需要读取所有网站的权限，因为视频可能在任何网站上。数据只发给你自己电脑上的程序。

## 自己编译

需要 Xcode 26 或更新版本。下载源码后打开 `boringNotch.xcodeproj`，在签名设置里换成自己的账号，再点运行。每个改动的编号和说明见 [diy/FEATURES.md](diy/FEATURES.md)。

## 致谢和许可

- 原项目：[TheBoredTeam/boring.notch](https://github.com/TheBoredTeam/boring.notch)，感谢所有贡献者。
- 自改部分在 Claude 的协助下完成。
- 本仓库沿用 [GPL-3.0](LICENSE) 许可：可以使用、修改和分发；再分发时要用同样的许可，并提供源码。
- 用到的其他开源项目见 [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)。
