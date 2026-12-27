// Whisper encoder steps for any Direct3D 11 GPU (shader model 5.0).
// One source, four entry points. `gemm` is built in several shapes because the
// fastest one differs between graphics chips; graphics.zig measures them.
// [loop] keeps the compiler from trying to unroll, which can take it minutes.
//   GR x GC  threads in a group
//   RB, CB   rows, and columns / 4, that one thread computes
//   REAL     float, or min16float where the chip has faster half precision
#ifndef GR
#define GR 16
#define GC 8
#define RB 4
#define CB 2
#define REAL float
#endif
#define JOIN(a, b) a##b
#define VEC4(t) JOIN(t, 4)

cbuffer Args : register(b0) {
    uint M, N, K, weightAt;    // weightAt counts uint4
    uint scaleAt, biasAt, flags, unused; // scaleAt counts halves, biasAt float4
};
StructuredBuffer<float4> X : register(t0);
StructuredBuffer<float4> P : register(t1); // biases and layer-norm weights
StructuredBuffer<uint4> W : register(t2);  // int8, 16 consecutive k per entry
StructuredBuffer<uint> S : register(t3);   // one half per 32 consecutive k
RWStructuredBuffer<float4> Y : register(u0);
RWStructuredBuffer<float4> R : register(u1);

float4 gelu(float4 x) {
    float4 a = abs(x) * 0.7071067811865476;
    float4 t = 1.0 / (1.0 + 0.3275911 * a);
    float4 p = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t;
    float4 e = 1.0 - p * exp(-a * a);
    return 0.5 * x * (1.0 + sign(x) * e);
}

// Y[M,N] = X[M,K] * W[N,K]^T, then bias (flag 1) and GELU (flag 2).
#define ROWS (GR * RB)
#define COLS (GC * CB * 4)
groupshared VEC4(REAL) tileX[ROWS * 4];
groupshared VEC4(REAL) tileW[COLS * 4];

[numthreads(GC, GR, 1)]
void gemm(uint3 group : SV_GroupID, uint3 lane : SV_GroupThreadID, uint tid : SV_GroupIndex) {
    const uint firstRow = group.y * ROWS, firstCol = group.x * COLS;
    float4 sum[RB][CB];
    uint r, c, q, i;
    [unroll] for (r = 0; r < RB; ++r)
        [unroll] for (c = 0; c < CB; ++c) sum[r][c] = 0;
    [loop] for (uint base = 0; base < K; base += 16) {
        [unroll] for (i = 0; i < (ROWS + GR * GC - 1) / (GR * GC); ++i) {
            uint slot = tid + i * GR * GC, row = firstRow + slot;
            if (slot < ROWS) {
                [unroll] for (q = 0; q < 4; ++q)
                    tileX[slot * 4 + q] = (VEC4(REAL))(row < M ? X[(row * K + base) / 4 + q] : 0);
            }
        }
        [unroll] for (i = 0; i < (COLS + GR * GC - 1) / (GR * GC); ++i) {
            uint slot = tid + i * GR * GC, col = firstCol + slot;
            if (slot < COLS) {
                uint4 bytes = 0;
                float scale = 0;
                if (col < N) {
                    uint at = scaleAt + (col * K + base) / 32;
                    bytes = W[weightAt + (col * K + base) / 16];
                    scale = f16tof32(S[at / 2] >> ((at & 1) * 16));
                }
                [unroll] for (q = 0; q < 4; ++q) {
                    int4 v = int4(bytes[q] << 24, bytes[q] << 16, bytes[q] << 8, bytes[q]) >> 24;
                    tileW[slot * 4 + q] = (VEC4(REAL))(v * scale);
                }
            }
        }
        GroupMemoryBarrierWithGroupSync();
        // Half precision only within the 16 products of a block. Adding up all
        // K of them in it would lose too much.
        VEC4(REAL) block[RB][CB];
        [unroll] for (r = 0; r < RB; ++r)
            [unroll] for (c = 0; c < CB; ++c) block[r][c] = (VEC4(REAL))0;
        [unroll] for (q = 0; q < 4; ++q) {
            VEC4(REAL) w[CB * 4];
            [unroll] for (c = 0; c < CB * 4; ++c) w[c] = tileW[(lane.x * CB * 4 + c) * 4 + q];
            [unroll] for (r = 0; r < RB; ++r) {
                VEC4(REAL) x = tileX[(lane.y * RB + r) * 4 + q];
                [unroll] for (c = 0; c < CB; ++c)
                    block[r][c] += VEC4(REAL)(dot(x, w[c * 4]), dot(x, w[c * 4 + 1]), dot(x, w[c * 4 + 2]), dot(x, w[c * 4 + 3]));
            }
        }
        [unroll] for (r = 0; r < RB; ++r)
            [unroll] for (c = 0; c < CB; ++c) sum[r][c] += (float4)block[r][c];
        GroupMemoryBarrierWithGroupSync();
    }
    [unroll] for (r = 0; r < RB; ++r) {
        uint row = firstRow + lane.y * RB + r;
        [unroll] for (c = 0; c < CB; ++c) {
            uint col = firstCol + (lane.x * CB + c) * 4;
            if (row < M && col < N) {
                float4 value = sum[r][c];
                if (flags & 1) value += P[biasAt + col / 4];
                if (flags & 2) value = gelu(value);
                Y[(row * N + col) / 4] = value;
            }
        }
    }
}

// Per row: Y += X + bias (flag 1), then R = layer norm of Y. N values a row;
// the gain is at biasAt, the shift one row later, the residual bias at scaleAt.
groupshared float part[64];
[numthreads(64, 1, 1)]
void norm(uint3 group : SV_GroupID, uint tid : SV_GroupIndex) {
    const uint row = group.x + group.y * 1024;
    const uint quads = row < M ? N / 4 : 0, start = row * quads;
    float4 v[5];
    float sum = 0;
    uint i;
    [unroll] for (i = 0; i < 5; ++i) {
        uint at = tid + i * 64;
        v[i] = 0;
        if (at < quads) {
            v[i] = Y[start + at];
            if (flags & 1) {
                v[i] += X[start + at] + P[scaleAt + at];
                Y[start + at] = v[i];
            }
        }
        sum += dot(v[i], 1.0);
    }
    part[tid] = sum;
    GroupMemoryBarrierWithGroupSync();
    float mean = 0;
    [unroll] for (i = 0; i < 64; ++i) mean += part[i];
    mean /= N;
    GroupMemoryBarrierWithGroupSync();
    sum = 0;
    [unroll] for (i = 0; i < 5; ++i) {
        if (tid + i * 64 < quads) {
            v[i] -= mean;
            sum += dot(v[i], v[i]);
        }
    }
    part[tid] = sum;
    GroupMemoryBarrierWithGroupSync();
    float variance = 0;
    [unroll] for (i = 0; i < 64; ++i) variance += part[i];
    const float inv = rsqrt(variance / N + 1e-5);
    [unroll] for (i = 0; i < 5; ++i) {
        uint at = tid + i * 64;
        if (at < quads) R[start + at] = v[i] * inv * P[biasAt + at] + P[biasAt + quads + at];
    }
}

// Rotary positions of the speaker model, in place on the q and k of rows of 3N.
// X holds 32 cosines and 32 sines a row.
[numthreads(64, 1, 1)]
void rope(uint3 group : SV_GroupID, uint tid : SV_GroupIndex) {
    const uint n = group.x * 64 + tid, pairs = N / 8, row = group.y;
    if (row < M && n < 2 * pairs) {
        const uint i = n % 8, at = row * (3 * N / 4) + (n / pairs) * (N / 4) + (n % pairs) / 8 * 16 + i;
        const float4 c = X[row * 16 + i], s = X[row * 16 + 8 + i], lo = Y[at], hi = Y[at + 8];
        Y[at] = lo * c - hi * s;
        Y[at + 8] = lo * s + hi * c;
    }
}

// Self-attention for one head (group.x) and 32 queries (group.y), heads of 64.
// X holds q, k and v next to each other in rows of 3N. The softmax is taken
// online: when a larger score appears, what was summed so far is scaled down.
groupshared float4 query[32 * 16];
groupshared float4 keys[32 * 16];
groupshared float4 values[32 * 16];
groupshared float score[32 * 32];
groupshared float top[64];
[numthreads(2, 32, 1)]
void attention(uint3 group : SV_GroupID, uint3 lane : SV_GroupThreadID, uint tid : SV_GroupIndex) {
    const uint head = group.x * 16, first = group.y * 32, width = 3 * N / 4;
    uint i, j;
    [unroll] for (i = 0; i < 8; ++i) {
        uint at = lane.x * 8 + i;
        query[lane.y * 16 + at] = first + lane.y < M ? X[(first + lane.y) * width + head + at] * 0.125 : 0;
    }
    float4 sum[8];
    [unroll] for (i = 0; i < 8; ++i) sum[i] = 0;
    float best = -1e30, total = 0;
    [loop] for (uint base = 0; base < M; base += 32) {
        const uint row = base + lane.y;
        [unroll] for (i = 0; i < 8; ++i) {
            uint at = lane.x * 8 + i;
            keys[lane.y * 16 + at] = row < M ? X[row * width + N / 4 + head + at] : 0;
            values[lane.y * 16 + at] = row < M ? X[row * width + N / 2 + head + at] : 0;
        }
        GroupMemoryBarrierWithGroupSync();
        float s[16];
        float high = -1e30;
        [unroll] for (j = 0; j < 16; ++j) s[j] = 0;
        [unroll] for (i = 0; i < 16; ++i) {
            float4 a = query[lane.y * 16 + i];
            [unroll] for (j = 0; j < 16; ++j) s[j] += dot(a, keys[(lane.x * 16 + j) * 16 + i]);
        }
        [unroll] for (j = 0; j < 16; ++j) {
            if (base + lane.x * 16 + j >= M) s[j] = -1e30;
            high = max(high, s[j]);
        }
        top[tid] = high;
        GroupMemoryBarrierWithGroupSync();
        const float now = max(best, max(top[lane.y * 2], top[lane.y * 2 + 1]));
        const float keep = exp(max(best - now, -87.0));
        best = now;
        total *= keep;
        [unroll] for (j = 0; j < 16; ++j) {
            float e = s[j] - now < -87.0 ? 0 : exp(s[j] - now);
            score[lane.y * 32 + lane.x * 16 + j] = e;
            total += e;
        }
        GroupMemoryBarrierWithGroupSync();
        [unroll] for (i = 0; i < 8; ++i) sum[i] *= keep;
        [loop] for (j = 0; j < 32; ++j) {
            float e = score[lane.y * 32 + j];
            [unroll] for (i = 0; i < 8; ++i) sum[i] += e * values[j * 16 + lane.x * 8 + i];
        }
        GroupMemoryBarrierWithGroupSync();
    }
    top[tid] = total;
    GroupMemoryBarrierWithGroupSync();
    const float inv = 1.0 / (top[lane.y * 2] + top[lane.y * 2 + 1] + 1e-6);
    if (first + lane.y < M) {
        [unroll] for (i = 0; i < 8; ++i)
            Y[(first + lane.y) * N / 4 + head + lane.x * 8 + i] = sum[i] * inv;
    }
}
