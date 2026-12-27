// nemo_stream.c — reference outputs from NVIDIA's own runtime (NeMo-Speech.cpp).
//
//   nemo_stream MODEL.gguf AUDIO.wav OUT_PREFIX [chunk right fifo cache update [gpu]]
//
// AUDIO: 16 kHz mono 16-bit. Geometry in 80 ms frames, default 9 4 264 264 222
// (NVIDIA's 1.04 s configuration). gpu = 0 or 1, default 1.
// Writes OUT_PREFIX.probs (i32 start, frames, speakers; f64 seconds per frame;
// f32 probabilities) and OUT_PREFIX.rttm with NVIDIA's default segmentation.
// Building: see README.md.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "nemo_speech/diar.h"

#define CK(x)                                                                        \
    do {                                                                             \
        if (x) {                                                                     \
            fprintf(stderr, "failed %s: %s\n", #x, nemo_speech_asr_last_error());    \
            return 1;                                                                \
        }                                                                            \
    } while (0)

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec * 1e-6;
}
static int by_value(const void* a, const void* b) {
    double x = *(const double*)a, y = *(const double*)b;
    return (x > y) - (x < y);
}

static short* read_wav(const char* path, size_t* n) {
    FILE* f = fopen(path, "rb");
    char riff[12], id[4];
    unsigned size;
    unsigned char fmt[16] = {0};
    if (!f || fread(riff, 1, 12, f) != 12) return NULL;
    while (fread(id, 1, 4, f) == 4 && fread(&size, 4, 1, f) == 1) {
        if (!memcmp(id, "data", 4)) {
            if (fmt[2] != 1 || (fmt[4] | fmt[5] << 8) != 16000 || fmt[14] != 16) return NULL;
            short* pcm = malloc(size);
            *n = fread(pcm, 1, size, f) / 2;
            fclose(f);
            return pcm;
        }
        size_t take = !memcmp(id, "fmt ", 4) ? 16 : 0;
        if (take && fread(fmt, 1, take, f) != take) return NULL;
        fseek(f, (long)(size + (size & 1) - take), SEEK_CUR);
    }
    return NULL;
}

int main(int argc, char** argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: nemo_stream MODEL.gguf AUDIO.wav OUT_PREFIX [chunk right fifo cache update [gpu]]\n");
        return 2;
    }
    int geo[6] = {9, 4, 264, 264, 222, 1};
    for (int i = 0; i < 6 && i + 4 < argc; i++) geo[i] = atoi(argv[i + 4]);
    size_t n = 0;
    short* pcm = read_wav(argv[2], &n);
    if (!pcm) {
        fprintf(stderr, "need a 16 kHz mono 16-bit WAV: %s\n", argv[2]);
        return 2;
    }

    nemo_speech_diar_model_config mc = {0};
    mc.size = sizeof mc;
    mc.model_path = argv[1];
    mc.chunk_frames = geo[0];
    mc.right_context_frames = geo[1];
    mc.left_context_frames = -1;
    mc.fifo_frames = geo[2];
    mc.spkcache_frames = geo[3];
    mc.update_period_frames = geo[4];
    mc.gpu = geo[5] ? 0 : -1; // device index
    nemo_speech_diar_model* m;
    CK(nemo_speech_diar_create(&mc, &m));
    nemo_speech_diar_stream* s;
    CK(nemo_speech_diar_stream_open(m, &s));
    const int k = nemo_speech_diar_num_speakers(m);
    const double spf = nemo_speech_diar_seconds_per_frame(m);

    const size_t block = 1280, cap = n / 160 + 400;
    float* all = malloc(cap * k * 4);
    float* tmp = malloc(cap * k * 4);
    double* steps = malloc((n / block + 2) * sizeof(double));
    size_t n_steps = 0;
    int64_t got = 0;
    double total = 0;
    for (size_t i = 0;; i += block) {
        const int last = i >= n;
        double t = now_ms();
        if (last) {
            CK(nemo_speech_diar_stream_finish(s));
        } else {
            float x[1280];
            const size_t len = n - i < block ? n - i : block;
            for (size_t j = 0; j < len; j++) x[j] = pcm[i + j] / 32768.f;
            CK(nemo_speech_diar_stream_push_f32(s, x, len, 16000));
        }
        const int64_t count = nemo_speech_diar_frame_count(s);
        t = now_ms() - t;
        total += t;
        if (count > got) {
            if (!last) steps[n_steps++] = t;
            // The runtime drops old frames after 20 minutes, so copy as they come.
            const int64_t start = nemo_speech_diar_frame_probs_start(s);
            CK(nemo_speech_diar_frame_probs(s, tmp, (count - start) * k));
            memcpy(all + got * k, tmp + (got - start) * k, (count - got) * k * 4);
            got = count;
        }
        if (last) break;
    }

    char path[1024];
    snprintf(path, sizeof path, "%s.probs", argv[3]);
    FILE* f = fopen(path, "wb");
    if (!f) return 1;
    int head[3] = {0, (int)got, k};
    fwrite(head, 4, 3, f);
    fwrite(&spf, 8, 1, f);
    fwrite(all, 4, got * k, f);
    fclose(f);

    nemo_speech_diar_segmentation_config sc = {0}; // zero = the runtime's defaults
    sc.size = sizeof sc;
    size_t count = 0;
    CK(nemo_speech_diar_segments(s, &sc, NULL, 0, &count));
    nemo_speech_diar_segment* seg = malloc((count + 1) * sizeof *seg);
    CK(nemo_speech_diar_segments(s, &sc, seg, count, &count));
    const char* id = strrchr(argv[3], '/');
    id = id ? id + 1 : argv[3];
    snprintf(path, sizeof path, "%s.rttm", argv[3]);
    f = fopen(path, "w");
    if (!f) return 1;
    for (size_t i = 0; i < count; i++)
        fprintf(f, "SPEAKER %s 1 %.3f %.3f <NA> <NA> spk%d <NA> <NA>\n", id, seg[i].start_time,
                seg[i].end_time - seg[i].start_time, seg[i].speaker);
    fclose(f);

    qsort(steps, n_steps, sizeof(double), by_value);
    if (n_steps)
        printf("audio=%.0fs frames=%lld rtfx=%.1f step_ms p50=%.1f p95=%.1f max=%.1f\n", n / 16000.0,
               (long long)got, n / 16.0 / total, steps[n_steps / 2], steps[n_steps * 95 / 100], steps[n_steps - 1]);
    nemo_speech_diar_stream_close(s);
    nemo_speech_diar_destroy(m);
    return 0;
}
