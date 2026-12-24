# Madi on Windows

On Windows x64, Madi transcribes WAV files on your PC, with the start and end time of every word. Your audio and transcripts are not uploaded.

## What works today

| | Windows |
|---|---|
| Transcribe a WAV file (PCM or float) | ✓ |
| Word timestamps, automatic language detection | ✓ |
| Runs on the CPU, or on an Intel or AMD GPU when it is faster | ✓ |
| Live transcription, speaker labels | — |
| Translation, AI summary | — |
| Export and automatic saving | — (copy line by line) |
| Updates inside the app | — |

The other chapters describe the Mac app. The Windows version is tested automatically, but it has not been checked on a range of real PCs yet.

## Getting it

There is no published Windows download yet. You build the ZIP or the installer yourself by following the [build guide](https://github.com/companyjupiter/madi/blob/main/apps/desktop/README.md#windows-x64-file-transcription).

- **ZIP:** extract the whole folder, then open **Madi.exe**. It needs the Microsoft WebView2 Runtime.
- **Installer:** installs Madi for the current user, and adds WebView2 if it is missing.

The build is not code-signed, so Windows may show a warning when you open it.

## First run

1. Open Madi. **Set up the speech model** appears.
2. Press **Download model** (~867 MB). Madi downloads it once and verifies it.
3. When it finishes, the file screen opens. After this Madi works without the internet.

## Transcribing a file

1. Choose the **Audio language**, or leave it on **Detect automatically**. You can pick Korean, English, Japanese or Chinese.
2. Press **Open WAV file** and choose a file.
3. Press **Start transcription**.
4. When it finishes, select **Detail** to see the start and end of each word, in seconds.
5. In **Detail**, use the copy button on a line to copy its text.

**Note**
- Madi does not save the transcript on Windows. Copy what you need before you close it.
- For MP3, M4A or video, convert the file to WAV first.

## Files on your PC

- **Speech model:** `%APPDATA%\Madi`
- **Graphics report:** after a transcription, open **Madi Graphics Report** from the Start menu (installer version), or open `%LOCALAPPDATA%\Madi\graphics.txt`. It shows whether the CPU or a GPU was used. It contains no audio, file name or transcript.

Remove the installer version in Windows Settings. The downloaded model stays; delete the `%APPDATA%\Madi` folder to remove it too.
