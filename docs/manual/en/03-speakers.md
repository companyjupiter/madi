# Speakers

Madi automatically works out who spoke during a meeting. All of this runs on this Mac.

> Madi's interface can be switched between 한국어 / English / 日本語 under **설정 (⌘,) → 표시 → 언어 / Language**. This manual writes the Korean label first, with the English UI label in parentheses.

## Automatic speaker separation

While recording and transcribing, Madi splits speech by speaker automatically.

- Each speaker gets a distinct **color** and a **Speaker N** label.
- Until Madi has heard enough to number a voice, the label reads **화자분리중…** (Separating speakers…).

**Note**
- You can turn this off with the **화자 분리** (Speaker separation) switch in **설정 (⌘,) → 녹음 → 화자** (Settings → Recording → Speakers).

## Speaker panel

Below **총 시간** (Total time) on the left of the transcript, Madi shows who spoke and for how long. It is there during a recording, after it, and when you reopen a saved meeting.

- **화자 N명** (N speakers): how many speakers Madi has told apart so far. **미확인** (Unknown) and voices still marked **화자분리중…** (Separating speakers…) are not counted.
- The color bar and the list show each speaker's talking time and share, longest first.
- **에너지 흐름** (Energy flow): how the talk went over time. Columns rise when people talk fast or take quick turns, and silence leaves a single gray dot. The dot colors show who was speaking. Click the graph to go to what was said at that moment.

**Note**
- During a recording the graph updates once a second. The two gray columns at the right edge show the current input level.
- A saved meeting keeps only the start time of each line, so talking times and the graph can differ slightly after you reopen it.

## Pinning the speaker count

If you know how many people are in the room, you can set it. For live meetings, try **자동** (Auto) first.

1. On the first screen, go to **회의 정보 → 화자** (Meeting info → Speakers).
2. Choose **자동** (Auto) **/ 2명 / 3명 / 4명 / 5명 이상** (2 / 3 / 4 / 5+ people). There is no "1" option — for a single presenter, turn **화자 분리** off instead.

**Note**
- Live meetings use the new speaker model only on **자동** (Auto). A pinned count uses the earlier method, and Auto was more accurate on the recordings we tested.
- Choose it **before** recording — it locks once recording starts.

### 미확인 (Unknown) speakers

When you **pin** the speaker count, any voice that clearly doesn't match one of the people you specified gets collected under **미확인** (Unknown). This stops a passer-by's one-liner or a burst of noise from being misattributed to one of your real speakers.

- **미확인** is not a person — it means "there's nowhere to put this." You cannot name it.
- It never appears when the count is left on Auto.

## Naming speakers

1. In the transcript or the speaker panel on the left, click a speaker label (e.g. **Speaker 1**).
2. Type the real name into the **이름 (예: 김부장)** (Name, e.g. Manager Kim) field.
3. Press **저장** (Save). The name applies to **all of that speaker's lines and to exports**.

**Note**
- Names apply to **this transcript only**. Madi will not recognize the same person automatically in your next meeting — you name them again each time.
- **미확인** (Unknown) cannot be named.

## AI speaker correction (after recording)

When recording ends, the on-device LLM reads the conversation and conservatively fixes **obvious speaker mis-splits** — one person's speech broken across two speakers, or a line attributed to the wrong person.

- Toggle it under **설정 (⌘,) → 번역 → AI 교정 (세션 종료 후)** (Settings → Translation → AI correction (after session)), switch **화자·언어 자동 교정** (Auto-correct speakers and language).
- When a correction is applied, a note appears above the transcript with a **화자 교정 되돌리기** (Undo speaker correction) button — **one click reverts all of it.**
- Requires the hardware-selected DNA3.0 translation model.

## Overlap markers

When two people talk at once, the saved **Markdown** transcript marks the line with **⟨+name 겹침⟩** (overlap), naming the second speaker who cut in.

**Note**
- The marker is not shown in the app window.
- Requires **중첩 발화 감지** (Overlapping speech detection) in **설정 (⌘,) → 녹음 → 화자**.
