import { invoke } from '@tauri-apps/api/core';
import { getCurrentWebviewWindow } from '@tauri-apps/api/webviewWindow';
import { browserFixture, windowsFileRuntime } from './bridge';
import { windowsFileArtwork } from './windowsArtwork';
import type { SpeakerRun } from './previewText';

export interface TranscriptLine {
  wordSpacing: boolean[];
  id: string; speaker: number; start: number; end: number; text: string; sourceRevision: string;
  words: Array<{ id: string; t0: number; t1: number; text: string; conf: number }>;
  speakerMargin: number; overlapSpeakers: number[]; editedText: string | null;
  translations: Record<string, string>; staleTranslations: Record<string, string>;
  editedTranslations: string[]; suppressedTranslations: string[];
}
export interface ReviewWord { lineId: string; wordIndex: number; text: string; t0: number; t1: number }
export interface TranscriptStatus { pipeline: { kind: string; count?: number; percent?: number | null; message?: string }; warning: string | null; activity: string | null; gapTimes: string[] }
export interface SummarySnapshot {
  minutes: number; status: 'idle' | 'generating' | 'ready' | 'failed' | 'modelMissing';
  sections: Array<{ start: number; end: number; text: string | null }>; remaining: number; saved: boolean;
}
export interface SpeakerActivity {
  speakersFound: number; shares: Array<{ speaker: number; seconds: number; fraction: number }>;
  energy: { values: number[]; speakerMix: Array<Array<{ speaker: number; share: number }>>; spanStart: number; spanEnd: number };
}
export interface FileSnapshot {
  speakerActivity: SpeakerActivity;
  summary: SummarySnapshot;
  status: TranscriptStatus;
  reconciling: boolean; reconcileNote: string | null; hasSpeakerCorrections: boolean; languageCorrectionsPending: number;
  revision: number; generation: number; hasSourceMedia: boolean;
  phase: { kind: 'idle' | 'processing' | 'done' | 'engineStarting' | 'ready' | 'recording' | 'paused' | 'flushing' } | { kind: 'countingDown'; remaining: number } | { kind: 'error'; message: string };
  live: { source: 'mic' | 'system' | 'both'; inputDevice: string | null; seconds: number; meter: number; captureEndedReason: string | null } | null;
  permissionIssue: 'microphoneDenied' | 'systemAudioDenied' | 'systemAudioRestartRequired' | null; admissionPending: boolean;
  fileName: string; sizeLabel: string; chunksDone: number; chunksTotal: number;
  translationQueueDepth: number; translationQueuedLines: number;
  translationBacklog: number; translationBackfillRemaining: number;
  reviewWords: ReviewWord[];
  lines: TranscriptLine[]; speakerNumbers: { numbers: Record<string, number> };
  speakerNames: Record<string, string>; partial: string; partialSpeakers: SpeakerRun[]; speakerIslandAbsorption: boolean;
  archive: { enabled: boolean; folder: string | null; transcript: string | null; error: string | null };
}
export type FileArtwork = Record<'follow' | 'folder' | 'export' | 'play' | 'cancel' | 'plus' | 'warning' | 'micChevron' | 'caption' | 'captionOn' | 'linePlay' | 'linePause' | 'reconcileWand' | 'reviewWarning' | 'reviewUp' | 'reviewDown' | 'reviewPlay' | 'reviewPause' | 'reviewPrevious' | 'reviewNext', { dataUrl: string; width: number; height: number }>;
export const fileArtwork = () => windowsFileRuntime ? Promise.resolve(windowsFileArtwork) : invoke<FileArtwork | null>('file_artwork');
export type FileEdit =
  | { type: 'revertReconcile' }
  | { type: 'summarize'; minutes: number }
  | { type: 'saveSummary' }
  | { type: 'line'; id: string; text: string }
  | { type: 'word'; id: string; index: number; text: string }
  | { type: 'translation'; id: string; language: string; text: string }
  | { type: 'speakerName'; speaker: number; name: string };
export const emptyFile: FileSnapshot = { speakerActivity: { speakersFound: 0, shares: [], energy: { values: [], speakerMix: [], spanStart: 0, spanEnd: 0 } }, summary: { minutes: 5, status: 'idle', sections: [], remaining: 0, saved: false }, reconciling: false, reconcileNote: null, hasSpeakerCorrections: false, languageCorrectionsPending: 0, status: { pipeline: { kind: 'idle' }, warning: null, activity: null, gapTimes: [] }, revision: 0, generation: 0, hasSourceMedia: false, phase: { kind: 'idle' }, live: null, permissionIssue: null, admissionPending: false, fileName: '', sizeLabel: '', chunksDone: 0, chunksTotal: 0, translationQueueDepth: 0, translationQueuedLines: 0, translationBacklog: 0, translationBackfillRemaining: 0, lines: [], reviewWords: [], speakerNumbers: { numbers: {} }, speakerNames: {}, partial: '', partialSpeakers: [], speakerIslandAbsorption: false, archive: { enabled: false, folder: null, transcript: null, error: null } };
export const fileSnapshot = () => browserFixture ? Promise.resolve(emptyFile) : invoke<FileSnapshot>('file_snapshot');
export const startFile = () => invoke<FileSnapshot>('file_start');
export const resetFile = (generation: number) => invoke<FileSnapshot>('file_reset', { generation });
export const editFile = (generation: number, edit: FileEdit) => invoke<FileSnapshot>('file_edit', { generation, edit });
export const copyLine = (generation: number, id: string) => invoke<void>('file_copy_line', { generation, id });
export const copySummary = (generation: number) => invoke<void>('file_copy_summary', { generation });
export const renameSpeaker = (generation: number, speaker: number, text: (key: string) => string) => invoke<FileSnapshot>('file_rename_speaker', { generation, speaker, labels: {
  title: text('Speaker name'), message: text('Applies to all of this speaker’s lines and exports.'), placeholder: text('Name (e.g. Alex)'), save: text('Save'), cancel: text('Cancel'),
} });
export async function watchFile(changed: (snapshot: FileSnapshot) => void) {
  if (browserFixture) return () => {};
  return getCurrentWebviewWindow().listen<FileSnapshot>('file-session-changed', event => changed(event.payload));
}

export type LiveControl = { type: 'pause' | 'resume' | 'stop' | 'cancelCountdown' } | { type: 'inputDevice'; value: string | null };
export const startLive = () => invoke<FileSnapshot>('live_start');
export const controlLive = (generation: number, command: LiveControl) => invoke<FileSnapshot>('live_control', { generation, command });
export const leaveFile = (generation: number, close = false) => invoke<FileSnapshot>('file_leave', { generation, close });
export const permissionAction = (generation: number, action: 'openSettings' | 'restart') => invoke<void>('live_permission_action', { generation, action });
