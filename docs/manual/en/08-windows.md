# Madi on Windows

On Windows x64, Madi also writes down a meeting while people talk, tells the speakers apart and translates. Everything runs on your PC. Your audio and transcripts are not uploaded.

## What works today

| | Windows |
|---|---|
| Live transcription (microphone, system audio, or both) | ✓ |
| Speaker labels | ✓ |
| Translation, AI summary | ✓ |
| Transcribe a WAV file (PCM or float) | ✓ |
| Word timestamps, automatic language detection | ✓ |
| Runs on the CPU, with help from integrated or discrete graphics for speech recognition | ✓ |
| Automatic saving, past meetings, export | ✓ |
| Play a line's audio; open MP3, M4A or video | — |
| Updates inside the app | — |

The other chapters describe the Mac app, but recording, speakers, translation and summaries look the same here. Where they say ⌘, use Ctrl. The Windows version is a test version: it is tested automatically, but it has not been tried on a wide range of Windows PCs. So far it has run mainly on an LG gram (Core i5, integrated graphics) and on AWS EC2.

## Getting it

1. Download **Madi-Setup-…-x64.exe** from the [latest release](https://github.com/companyjupiter/madi/releases/latest).
2. Open it. The installer is not code-signed, so Windows shows a warning: choose **More info → Run anyway**.
3. The installer sets Madi up for the current user, and adds the Microsoft WebView2 Runtime if it is missing.

To make sure the file is the published one, compare the SHA-256 from `Get-FileHash` in PowerShell with the one in the release. Madi on Windows does not update itself. For a new version, download and run the new installer. To build a portable ZIP or the installer yourself, follow the [build guide](https://github.com/companyjupiter/madi/blob/main/apps/desktop/README.md#windows-x64-file-transcription).

## What you need

- **Processor:** an x64 CPU with AVX2, which most PCs since 2013 have. Older processors can only transcribe files.
- **Memory:** 16 GB is recommended. With 8 GB or more, Madi loads the speech model when it opens, which takes about 1 GB. Translation uses the small DNA 3.0 2B model (about 1.3 GB), which suits live meetings.
- **Speed:** speech recognition and translation share the CPU. On a slow PC, text and translations appear later, and Madi shows fewer previews so that finished sentences come first.

## Limits on integrated graphics

An integrated graphics chip, such as Intel Iris Xe, has almost no memory of its own. It shares the PC's memory, speed and power with the CPU, so it takes work off the CPU but is no faster than it. Madi gives it the heaviest step of speech recognition and telling speakers apart. The CPU does the rest, including all of the translation.

Measured on a laptop with a Core i5-1340P, Iris Xe and 16 GB, with test builds of 1.1.0:

| Live meeting | How long after a sentence its final text appears |
|---|---|
| Transcription only, first minute | 3–6 seconds |
| Transcription only, second minute | 7–12 seconds |
| With translation | usually 4–10 seconds, up to 25; the translation follows 2–4 seconds later |

If the text falls too far behind:

- Do not choose an **Output language**. Translation is what such a PC cannot keep up with.
- Turn off **Live preview** in Settings.
- Plug the PC in and set Windows' power mode to **Best performance**.

The released build pauses the preview while it is behind. How much that helps has not been measured on a PC yet, and neither has the speed of discrete graphics.

## First run

1. Open Madi. **Set up Madi for this PC** appears.
2. Press **Download recommended setup** to include translation and summaries, or **Set up transcription only**. The speech model is about 867 MB, and the 107 MB speaker model comes with it. Madi downloads them once and verifies them.
3. When it finishes, the first screen opens. After this Madi works without the internet.

## Recording a meeting

1. In the menu to the left of **Start recording now**, choose a microphone, **System audio** (whatever the PC plays) or **Mic + system**. Use **Mic + system** for online meetings.
2. Choose an **Output language** if you want a translation.
3. Press **Start recording now** (Ctrl+R). While recording, Ctrl+P pauses and Ctrl+R stops.

**Note**
- Windows asks for no permission for system audio. If the microphone is blocked, turn on access for desktop apps in Windows Settings → Privacy & security → Microphone.
- Through loudspeakers, the other side also reaches your microphone. Earphones give a more accurate transcript.

## Transcribing a file

1. Choose the **Input language**, or leave it on **Auto**. You can pick Korean, English, Japanese or Chinese.
2. Press **Choose a WAV file or drag & drop** and pick a file, or drop one on the window.
3. Press **Start from file**.
4. When it finishes, select **Detail** to see the start and end of each word, in seconds.
5. In **Detail**, use the copy button on a line to copy its text.

**Note**
- Playing a line's audio is not on Windows yet.
- For MP3, M4A or video, convert the file to WAV first.

## Saving and reopening

- With **Auto-save** on, Madi writes a Markdown file to `madi` in your Documents folder when transcription finishes, and updates it when you correct the text. Turn it off or change the folder under **Past meetings** or in Settings → **Save**.
- **Past meetings**, at the top right of the first screen, reopens a saved meeting. **Stats** shows how many meetings you have and how long they were.
- **Export**, beside the transcript, writes Markdown, SRT, VTT, plain text or JSON.

## Files on your PC

- **Transcripts:** `madi` in your Documents folder, or the folder you chose
- **Models:** `%APPDATA%\Madi`
- **Diagnostics:** if Madi is slow or stops, press Settings → **Model** → **Copy diagnostics** and send the result. It holds model loading times, transcription and translation speed, the graphics chips found and which one was chosen. It holds no words, audio or file names. If the app does not open, use **Madi Diagnostics** in the Start menu (installer version), or `diagnostics.txt` and `graphics.txt` in `%LOCALAPPDATA%\Madi`.

Remove the installer version in Windows Settings. The downloaded model stays; delete the `%APPDATA%\Madi` folder to remove it too.
