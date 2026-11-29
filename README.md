# GPT Welcome

为 macOS ChatGPT 桌面客户端提供独立的冷启动动画。这个社区版本基于 Andrew-max365 的 [GPT Welcome](https://github.com/Andrew-max365/gpt-welcome-animation) 1.0.2。

## 下载与安装

在本仓库的 Releases 页面下载 `GPT-Welcome-macOS-arm64-build12.zip`。此安装包适用于 Apple 芯片 Mac、macOS 14 或更新版本，以及标识为 `com.openai.codex` 的 ChatGPT 桌面客户端。

1. 解压 ZIP，把 `GPT Welcome.app` 拖到「应用程序」。
2. 双击 GPT Welcome，选择「启用」。如果系统要求批准登录项，请在系统设置里允许 GPT Welcome。
3. 在菜单栏选择「预览开启动画」即可查看效果。下次完全退出并重新打开 ChatGPT 时，动画会自动播放。

本版使用本地签名，未经 Apple 公证。如果 macOS 拦截了下载的应用，可以按下方步骤在自己的 Mac 上构建。

## 动画

彩虹编织标志随启动进度缓慢旋转，背景跟随 ChatGPT 的浅色、深色或系统外观。启动提示依次为 **Waking up the workspace** 和 **Preparing the main window**。

双击应用查看登录项状态，或从菜单栏星光图标选择「预览开启动画」。预览在前台 ChatGPT 窗口上播放。没有可用窗口时，会打开独立的 5 秒预览面板。

冷启动动画读取当前 ChatGPT 进程的启动里程碑。识别到主界面就绪后，等待 0.15 秒再进入 0.60 秒羽化转场。冷启动去重保留原来的 PID 与前台激活判定。动画起止事件记录在 `~/Library/Logs/GPTWelcome/playback.log`。

## 本地构建

需要 macOS 14 或更新版本和 Xcode Command Line Tools。在终端运行：

```sh
bash Scripts/build.sh
```

脚本绘制并打包 1024 像素应用图标，编译和签名应用，再运行自测。默认产物为 `dist/GPT Welcome.app`，也可用第一个参数指定新输出路径。
