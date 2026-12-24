# 在 Windows 上使用

在 Windows x64 上，Madi 在你的电脑中转写 WAV 文件，并显示每个词的开始和结束时间。音频和转写稿不会上传。

App 界面没有中文，下面以英文界面为准。

## 目前可用的功能

| | Windows |
|---|---|
| 转写 WAV 文件（PCM、float） | ✓ |
| 词级时间戳、语言自动检测 | ✓ |
| 使用 CPU 运行；Intel 或 AMD GPU 更快时使用 GPU | ✓ |
| 实时转写、说话人区分 | — |
| 翻译、AI 摘要 | — |
| 导出、自动保存 | —（可逐行复制） |
| App 内更新 | — |

其他章节介绍的都是 Mac 版。Windows 版经过自动测试，但尚未在多种真实电脑上验证。

## 获取方式

目前还没有公开发布的 Windows 安装包。请按照[构建说明](https://github.com/companyjupiter/madi/blob/main/apps/desktop/README.md#windows-x64-file-transcription)自行构建 ZIP 或安装程序。

- **ZIP：** 解压整个文件夹，然后打开 **Madi.exe**。需要 Microsoft WebView2 Runtime。
- **安装程序：** 为当前用户安装 Madi；如果缺少 WebView2，会一并安装。

构建结果没有代码签名，打开时 Windows 可能会显示警告。

## 首次运行

1. 打开 Madi，会出现 **Set up the speech model**（设置语音模型）。
2. 按 **Download model**（下载模型，约 867 MB）。只需下载一次，文件会经过校验。
3. 完成后会打开文件界面。此后无需联网即可使用。

## 转写文件

1. 选择 **Audio language**（音频语言），或保留 **Detect automatically**（自动检测）。可选韩语、英语、日语和中文。
2. 按 **Open WAV file**（打开 WAV 文件）并选择文件。
3. 按 **Start transcription**（开始转写）。
4. 完成后选择 **Detail**（详细），以秒为单位查看每个词的开始和结束时间。
5. 在 **Detail** 视图中，按某一行的复制按钮即可复制该行。

**说明**
- 在 Windows 上不会保存转写稿。关闭前请复制你需要的内容。
- MP3、M4A 或视频请先转换为 WAV。

## 保存在电脑上的文件

- **语音模型：** `%APPDATA%\Madi`
- **图形报告：** 转写完成后，从开始菜单打开 **Madi Graphics Report**（安装程序版本），或打开 `%LOCALAPPDATA%\Madi\graphics.txt`。它显示使用的是 CPU 还是 GPU，不包含音频、文件名或转写稿。

安装程序版本可在 Windows 设置中卸载。已下载的模型会保留；如需一并删除，请删除 `%APPDATA%\Madi` 文件夹。
