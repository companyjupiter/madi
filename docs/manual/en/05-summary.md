# AI summary

When a transcript is done, Madi can condense it with an on-device language model. The summary follows the clock: one section for every 5 or 10 minutes, with short points in the order things were said. **Neither the transcript nor the summary leaves this Mac.**

## First: the translation/summary model

Summaries use the same model as translation: DNA3.0-2B on an 8 GB Mac, 4B on 16 GB or more. To download it, open **Settings (⌘,) → Translation**. If the model is missing, the summary window tells you so.

## Making a summary

1. When transcription finishes, press **요약** (Summary) at the top of the transcript.
2. The summary starts at once, in 5-minute sections. Each section appears as soon as it is ready.
3. To use longer sections, choose **10분마다** (Every 10 min). Madi makes the summary again.

Each section shows its start and end time. The summary is written in the language of the transcript.

**Note**
- The button appears after recording or transcription has finished and there is text. It is dimmed while AI correction is running.
- A last stretch shorter than a minute joins the section before it.
- If one section could not be summarized, the others stay. Press **다시 생성** (Regenerate) to try again.

## Copying and saving

- **복사** (Copy) — copies the whole summary.
- **전사 옆에 저장** (Save beside transcript) — saves a Markdown file next to the saved transcript, with ` 요약.md` at the end of its name. It appears once the transcript itself has been saved.

## What a summary is not

The model restates what was said in each section. It does not pick out decisions or tasks, and it can miss or misstate a detail. Check important points in the transcript.
