// diar_ops.metal — Nemotron 3 Diarization encoder: the one step the Whisper
// encoder kernels do not cover (rotary position embedding).
#include <metal_stdlib>
using namespace metal;

// rope_split_qkv — QKV[T][3*D] → Q/K/V [rows][D] (f16), rotating Q and K.
// Pairs are (j, j+32) inside each 64-wide head (GPT-NeoX order); rot[t][j] =
// (cos, sin)(t * base^(-2j/64)). Rows T..rows are zeroed: attention reads keys
// and values in tiles of 32.
kernel void rope_split_qkv(
    device const half*   qkv [[buffer(0)]],
    device half*         q   [[buffer(1)]],
    device half*         k   [[buffer(2)]],
    device half*         v   [[buffer(3)]],
    device const float2* rot [[buffer(4)]],   // [max T][32]
    constant uint& T    [[buffer(5)]],
    constant uint& rows [[buffer(6)]],
    constant uint& D    [[buffer(7)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid >= rows * D) return;
    const uint t = gid / D;
    const uint i = gid - t * D;
    if (t >= T) { q[gid] = 0; k[gid] = 0; v[gid] = 0; return; }
    device const half* row = qkv + (ulong)t * 3 * D;
    const uint j = i & 31;
    const bool hi = (i & 32) != 0;
    const uint a = i & ~32u, b = i | 32u;
    const float2 cs = rot[t * 32 + j];
    const float qa = row[a], qb = row[b], ka = row[D + a], kb = row[D + b];
    q[gid] = (half)(hi ? qa * cs.y + qb * cs.x : qa * cs.x - qb * cs.y);
    k[gid] = (half)(hi ? ka * cs.y + kb * cs.x : ka * cs.x - kb * cs.y);
    v[gid] = row[2 * D + i];
}
