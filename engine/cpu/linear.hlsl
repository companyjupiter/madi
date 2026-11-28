// Row-major Y[M,N] = X[M,K] * W[N,K]^T. Each group computes a 64x64 tile.
cbuffer Shape : register(b0) { uint M; uint N; uint K; uint padding; };
StructuredBuffer<float> X : register(t0);
StructuredBuffer<float> W : register(t1);
RWStructuredBuffer<float> Y : register(u0);
groupshared float tileX[64][17];
groupshared float tileW[64][17];

[numthreads(16,16,1)]
void main(uint3 group : SV_GroupID, uint3 lane : SV_GroupThreadID, uint tid : SV_GroupIndex) {
    const uint firstRow = group.y * 64, firstCol = group.x * 64;
    float4 sum[4];
    [unroll] for (uint r = 0; r < 4; ++r) sum[r] = float4(0, 0, 0, 0);
    for (uint base = 0; base < K; base += 16) {
        [unroll] for (uint part = 0; part < 4; ++part) {
            uint row = tid / 16 + part * 16, inner = base + tid % 16;
            tileX[row][tid % 16] = firstRow + row < M && inner < K ? X[(firstRow + row)*K + inner] : 0;
            tileW[row][tid % 16] = firstCol + row < N && inner < K ? W[(firstCol + row)*K + inner] : 0;
        }
        GroupMemoryBarrierWithGroupSync();
        [unroll] for (uint j = 0; j < 16; ++j) {
            float4 weight = float4(tileW[lane.x][j], tileW[lane.x+16][j], tileW[lane.x+32][j], tileW[lane.x+48][j]);
            [unroll] for (uint r = 0; r < 4; ++r)
                sum[r] += tileX[lane.y + 16*r][j] * weight;
        }
        GroupMemoryBarrierWithGroupSync();
    }
    [unroll] for (uint r = 0; r < 4; ++r) {
        uint row = firstRow + lane.y + 16*r;
        [unroll] for (uint c = 0; c < 4; ++c) {
            uint col = firstCol + lane.x + 16*c;
            if (row < M && col < N) Y[row*N + col] = sum[r][c];
        }
    }
}
