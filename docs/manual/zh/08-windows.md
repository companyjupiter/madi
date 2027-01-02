# 在 Windows 上使用

在 Windows x64 上，Madi 同样可以实时转写会议、区分说话人并翻译。一切都在你的电脑中处理，音频和转写稿不会上传。

App 界面没有中文，下面以英文界面为准。

## 目前可用的功能

| | Windows |
|---|---|
| 实时转写（麦克风、系统音频或两者） | ✓ |
| 说话人区分 | ✓ |
| 翻译、AI 摘要 | ✓ |
| 转写 WAV 文件（PCM、float） | ✓ |
| 词级时间戳、语言自动检测 | ✓ |
| 使用 CPU 运行，集成或独立显卡协助语音识别 | ✓ |
| 自动保存、以往会议、导出 | ✓ |
| 逐行播放音频；打开 MP3、M4A 或视频 | — |
| App 内更新 | — |

其他章节介绍的是 Mac 版，但录音、说话人、翻译和摘要的界面相同。文中的 ⌘ 请换成 Ctrl。Windows 版是测试版：经过自动测试，但尚未在各种 Windows 电脑上试用。目前主要在 LG gram（Core i5，集成显卡）和 AWS EC2 上试过。

## 获取方式

1. 从[最新版本](https://github.com/companyjupiter/madi/releases/latest)下载 **Madi-Setup-…-x64.exe**。
2. 打开文件。安装程序没有代码签名，Windows 会显示警告，请选择 **更多信息 → 仍要运行**。
3. 安装程序会为当前用户安装 Madi；如果缺少 Microsoft WebView2 Runtime，会一并安装。

要确认文件与发布的一致，请用 PowerShell 的 `Get-FileHash` 算出 SHA-256，并与发布页上的值比较。Windows 版不会自动更新；有新版本时，请下载并运行新的安装程序。如需自行构建便携 ZIP 或安装程序，请参阅[构建说明](https://github.com/companyjupiter/madi/blob/main/apps/desktop/README.md#windows-x64-file-transcription)。

## 所需配置

- **处理器：** 支持 AVX2 的 x64 CPU（2013 年以后的大多数电脑）。更旧的处理器只能转写文件。
- **内存：** 建议 16 GB。内存达到 8 GB 时，Madi 会在启动时预先加载语音模型，约占 1 GB。翻译使用适合实时会议的小模型（DNA 3.0 2B，约 1.3 GB）。
- **速度：** 语音识别和翻译共用 CPU。电脑较慢时，文字和译文会晚一些出现，并且会减少预览，优先处理已确定的句子。

## 集成显卡的限制

Intel Iris Xe 这类集成显卡几乎没有自己的显存。它与 CPU 共用电脑的内存、速度和功耗，因此只能分担 CPU 的工作，并不比 CPU 更快。Madi 把语音识别中最重的一步和说话人区分交给集成显卡，包括翻译在内的其余工作都由 CPU 完成。

以下数值是在一台 Core i5-1340P、Iris Xe、16 GB 内存的笔记本上用 1.1.0 测试版测得的。

| 实时会议 | 一句话说完到最终文字出现的时间 |
|---|---|
| 仅转写，第一分钟 | 3～6 秒 |
| 仅转写，第二分钟 | 7～12 秒 |
| 同时翻译 | 通常 4～10 秒，最长 25 秒；译文再晚 2～4 秒 |

如果文字落后太多：

- 不要选择 **Output language**（输出语言）。这类电脑跟不上的主要是翻译。
- 在设置中关闭 **Live preview**（实时预览）。
- 接通电源，并把 Windows 的电源模式设为最佳性能。

发布的版本在落后时会暂停预览。这能改善多少，以及独立显卡的速度，都还没有在真实电脑上测量。

## 首次运行

1. 打开 Madi，会出现 **Set up Madi for this PC**（为这台电脑准备 Madi）。
2. 如需翻译和摘要，按 **Download recommended setup**（下载推荐配置）；只需转写则按 **Set up transcription only**（仅转写）。语音模型约 867 MB，并会一同下载 107 MB 的说话人模型。只需下载一次，文件会经过校验。
3. 完成后会打开首屏。此后无需联网即可使用。

## 录制会议

1. 在 **Start recording now**（立即开始录音）左侧的菜单中选择麦克风、**System audio**（系统音频，即电脑播放的声音）或 **Mic + system**（麦克风 + 系统）。在线会议请选 **Mic + system**。
2. 需要翻译时选择 **Output language**（输出语言）。
3. 按 **Start recording now**（Ctrl+R）。录音时按 Ctrl+P 暂停，按 Ctrl+R 停止。

**说明**
- Windows 不会为系统音频请求权限。如果麦克风被禁用，请在 Windows 设置 → 隐私和安全性 → 麦克风中允许桌面应用访问。
- 用扬声器收听时，对方的声音也会进入麦克风。使用耳机会更准确。

## 转写文件

1. 选择 **Input language**（输入语言），或保留 **Auto**（自动）。可选韩语、英语、日语和中文。
2. 按 **Choose a WAV file or drag & drop**（选择 WAV 文件或拖放）并选择文件，也可以把文件拖到窗口中。
3. 按 **Start from file**（从文件开始）。
4. 完成后选择 **Detail**（详细），以秒为单位查看每个词的开始和结束时间。
5. 在 **Detail** 视图中，按某一行的复制按钮即可复制该行。

**说明**
- Windows 上还没有逐行播放音频。
- MP3、M4A 或视频请先转换为 WAV。

## 保存与重新打开

- 开启 **Auto-save**（自动保存）后，转写完成时会在“文档”文件夹的 `madi` 中保存 Markdown 文件，你修改的内容也会写入同一个文件。可以在 **Past meetings** 或设置的 **Save** 中关闭它或更换文件夹。
- 首屏右上角的 **Past meetings**（以往会议）可以重新打开已保存的会议。**Stats**（统计）显示会议数量和时长。
- 转写界面的 **Export**（导出）可以导出 Markdown、SRT、VTT、纯文本或 JSON。

## 保存在电脑上的文件

- **转写稿：** “文档”文件夹中的 `madi`，或你自己选择的文件夹
- **模型：** `%APPDATA%\Madi`
- **诊断信息：** 如果 Madi 很慢或停住，请按设置 → **Model** → **Copy diagnostics**，并把内容发给我们。其中有模型加载时间、转写和翻译速度、找到的显卡以及选择结果，不包含会议内容、音频或文件名。如果应用打不开，请从开始菜单打开 **Madi Diagnostics**（安装程序版本），或打开 `%LOCALAPPDATA%\Madi` 中的 `diagnostics.txt` 和 `graphics.txt`。

安装程序版本可在 Windows 设置中卸载。已下载的模型会保留；如需一并删除，请删除 `%APPDATA%\Madi` 文件夹。
