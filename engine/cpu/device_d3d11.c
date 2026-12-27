// The Direct3D 11 half of graphics.zig: adapters, buffers, shaders, dispatch.
// The shader compiler comes from Windows at run time, so nothing is installed.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <initguid.h>
#include <windows.h>
#include <d3d11_3.h>
#include <d3dcompiler.h>
#include <dxgi1_2.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern const char *madi_encoder_hlsl;

typedef struct {
    char name[256];
    uint64_t driver, dedicated, shared;
    uint32_t integrated;
} Info;
typedef struct {
    ID3D11Device *device;
    ID3D11DeviceContext *context;
    ID3D11Buffer *args, *staging;
    UINT staging_bytes;
} Device;
typedef struct {
    ID3D11Buffer *data;
    ID3D11ShaderResourceView *input;
    ID3D11UnorderedAccessView *output;
} Buffer;

static char message[512];
const char *madi_gfx_error(void) { return message; }
static int failed(HRESULT hr, const char *what) {
    if (SUCCEEDED(hr)) return 0;
    snprintf(message, sizeof message, "%s: HRESULT 0x%08lx", what, (unsigned long)hr);
    return 1;
}
#define RELEASE(T, p) do { if (p) { T##_Release(p); (p) = NULL; } } while (0)

/// The nth adapter that is real hardware, in the order Windows lists them.
static IDXGIAdapter1 *adapter(uint32_t wanted) {
    IDXGIFactory1 *factory = NULL;
    if (failed(CreateDXGIFactory1(&IID_IDXGIFactory1, (void **)&factory), "CreateDXGIFactory1")) return NULL;
    IDXGIAdapter1 *found = NULL, *next = NULL;
    for (UINT i = 0; !found && IDXGIFactory1_EnumAdapters1(factory, i, &next) == S_OK; ++i) {
        DXGI_ADAPTER_DESC1 d;
        const int hardware = SUCCEEDED(IDXGIAdapter1_GetDesc1(next, &d)) &&
            (!(d.Flags & (DXGI_ADAPTER_FLAG_SOFTWARE | DXGI_ADAPTER_FLAG_REMOTE)) || getenv("MADI_GRAPHICS_SOFTWARE"));
        if (hardware && wanted-- == 0) found = next;
        else IDXGIAdapter1_Release(next);
    }
    IDXGIFactory1_Release(factory);
    return found;
}

static HRESULT create(IDXGIAdapter1 *a, ID3D11Device **device, ID3D11DeviceContext **context) {
    const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0};
    return D3D11CreateDevice((IDXGIAdapter *)a, D3D_DRIVER_TYPE_UNKNOWN, NULL, 0, levels, 2, D3D11_SDK_VERSION, device, NULL, context);
}

uint32_t madi_gfx_list(Info *out, uint32_t max) {
    uint32_t n = 0;
    IDXGIAdapter1 *a;
    while (n < max && (a = adapter(n))) {
        Info *info = &out[n];
        memset(info, 0, sizeof *info);
        DXGI_ADAPTER_DESC1 d;
        IDXGIAdapter1_GetDesc1(a, &d);
        WideCharToMultiByte(CP_UTF8, 0, d.Description, -1, info->name, sizeof info->name - 1, NULL, NULL);
        info->dedicated = d.DedicatedVideoMemory;
        info->shared = d.SharedSystemMemory;
        LARGE_INTEGER driver;
        if (SUCCEEDED(IDXGIAdapter1_CheckInterfaceSupport(a, &IID_IDXGIDevice, &driver))) info->driver = driver.QuadPart;
        // The driver says whether the chip shares the memory of the CPU. Without
        // an answer, little memory of its own means the same.
        info->integrated = d.DedicatedVideoMemory < 1ull << 30;
        ID3D11Device *device = NULL;
        if (SUCCEEDED(create(a, &device, NULL))) {
            D3D11_FEATURE_DATA_D3D11_OPTIONS2 options;
            if (SUCCEEDED(ID3D11Device_CheckFeatureSupport(device, D3D11_FEATURE_D3D11_OPTIONS2, &options, sizeof options)))
                info->integrated = options.UnifiedMemoryArchitecture != 0;
            ID3D11Device_Release(device);
        }
        IDXGIAdapter1_Release(a);
        ++n;
    }
    return n;
}

void madi_gfx_close(Device *g) {
    RELEASE(ID3D11Buffer, g->staging);
    RELEASE(ID3D11Buffer, g->args);
    RELEASE(ID3D11DeviceContext, g->context);
    RELEASE(ID3D11Device, g->device);
    free(g);
}

Device *madi_gfx_open(uint32_t index) {
    message[0] = 0;
    IDXGIAdapter1 *a = adapter(index);
    if (!a) return NULL;
    Device *g = calloc(1, sizeof *g);
    HRESULT hr = create(a, &g->device, &g->context);
    IDXGIAdapter1_Release(a);
    if (SUCCEEDED(hr)) {
        const D3D11_BUFFER_DESC d = {.ByteWidth = 32, .Usage = D3D11_USAGE_DEFAULT, .BindFlags = D3D11_BIND_CONSTANT_BUFFER};
        hr = ID3D11Device_CreateBuffer(g->device, &d, NULL, &g->args);
    }
    if (failed(hr, "D3D11CreateDevice")) {
        madi_gfx_close(g);
        return NULL;
    }
    return g;
}

/// Lets other programs go first on the chip. Only the prebuilt translation engine,
/// which is linked with this file, calls it. The lowest priority, -7, is for
/// idle time and might never get a turn. A driver that refuses changes nothing.
void madi_gfx_background(Device *g) {
    IDXGIDevice *device;
    if (FAILED(ID3D11Device_QueryInterface(g->device, &IID_IDXGIDevice, (void **)&device))) return;
    IDXGIDevice_SetGPUThreadPriority(device, -4);
    IDXGIDevice_Release(device);
}

/// Bytecode for one entry point, to be freed with `madi_gfx_free`.
void *madi_gfx_compile(const char *entry, const uint32_t shape[4], uint32_t half, uint32_t *bytes) {
    static pD3DCompile compile;
    if (!compile) {
        HMODULE library = LoadLibraryExW(L"d3dcompiler_47.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (library) compile = (pD3DCompile)(void *)GetProcAddress(library, "D3DCompile");
        if (!compile) {
            snprintf(message, sizeof message, "d3dcompiler_47.dll is missing");
            return NULL;
        }
    }
    char size[4][12];
    for (int i = 0; i < 4; ++i) snprintf(size[i], sizeof size[i], "%u", shape[i]);
    const D3D_SHADER_MACRO macros[] = {
        {"GR", size[0]}, {"GC", size[1]}, {"RB", size[2]}, {"CB", size[3]}, {"REAL", half ? "min16float" : "float"}, {NULL, NULL}};
    ID3DBlob *code = NULL, *log = NULL;
    // The driver optimizes again for its chip. Level 3 takes this compiler far
    // longer and leaves the driver the same work.
    HRESULT hr = compile(madi_encoder_hlsl, strlen(madi_encoder_hlsl), "encoder.hlsl", macros, NULL, entry, "cs_5_0", D3DCOMPILE_OPTIMIZATION_LEVEL1, 0, &code, &log);
    void *result = NULL;
    if (FAILED(hr) && log) snprintf(message, sizeof message, "%.*s", (int)sizeof message - 1, (const char *)ID3D10Blob_GetBufferPointer(log));
    else if (!failed(hr, "D3DCompile")) {
        *bytes = (uint32_t)ID3D10Blob_GetBufferSize(code);
        result = malloc(*bytes);
        if (result) memcpy(result, ID3D10Blob_GetBufferPointer(code), *bytes);
    }
    RELEASE(ID3D10Blob, code);
    RELEASE(ID3D10Blob, log);
    return result;
}
void madi_gfx_free(void *data) { free(data); }

/// NULL also when `code` is damaged: Direct3D checks its own checksum.
ID3D11ComputeShader *madi_gfx_shader(Device *g, const void *code, uint32_t bytes) {
    ID3D11ComputeShader *shader = NULL;
    failed(ID3D11Device_CreateComputeShader(g->device, code, bytes, NULL, &shader), "CreateComputeShader");
    return shader;
}
void madi_gfx_shader_free(ID3D11ComputeShader *shader) { ID3D11ComputeShader_Release(shader); }

void madi_gfx_buffer_free(Buffer *b) {
    RELEASE(ID3D11UnorderedAccessView, b->output);
    RELEASE(ID3D11ShaderResourceView, b->input);
    RELEASE(ID3D11Buffer, b->data);
    free(b);
}

Buffer *madi_gfx_buffer(Device *g, uint32_t bytes, uint32_t stride, const void *data) {
    Buffer *b = calloc(1, sizeof *b);
    const D3D11_BUFFER_DESC d = {
        .ByteWidth = bytes,
        .Usage = data ? D3D11_USAGE_IMMUTABLE : D3D11_USAGE_DEFAULT,
        .BindFlags = D3D11_BIND_SHADER_RESOURCE | (data ? 0 : D3D11_BIND_UNORDERED_ACCESS),
        .MiscFlags = D3D11_RESOURCE_MISC_BUFFER_STRUCTURED,
        .StructureByteStride = stride,
    };
    const D3D11_SUBRESOURCE_DATA initial = {.pSysMem = data};
    HRESULT hr = ID3D11Device_CreateBuffer(g->device, &d, data ? &initial : NULL, &b->data);
    if (SUCCEEDED(hr)) hr = ID3D11Device_CreateShaderResourceView(g->device, (ID3D11Resource *)b->data, NULL, &b->input);
    if (SUCCEEDED(hr) && !data) hr = ID3D11Device_CreateUnorderedAccessView(g->device, (ID3D11Resource *)b->data, NULL, &b->output);
    if (!failed(hr, "CreateBuffer")) return b;
    madi_gfx_buffer_free(b);
    return NULL;
}

void madi_gfx_write(Device *g, Buffer *b, const void *data, uint32_t bytes) {
    const D3D11_BOX box = {0, 0, 0, bytes, 1, 1};
    ID3D11DeviceContext_UpdateSubresource(g->context, (ID3D11Resource *)b->data, 0, &box, data, 0, 0);
}

uint32_t madi_gfx_read(Device *g, Buffer *b, void *out, uint32_t bytes) {
    if (g->staging_bytes < bytes) {
        RELEASE(ID3D11Buffer, g->staging);
        g->staging_bytes = 0;
        const D3D11_BUFFER_DESC d = {.ByteWidth = bytes, .Usage = D3D11_USAGE_STAGING, .CPUAccessFlags = D3D11_CPU_ACCESS_READ};
        if (failed(ID3D11Device_CreateBuffer(g->device, &d, NULL, &g->staging), "CreateBuffer")) return 0;
        g->staging_bytes = bytes;
    }
    const D3D11_BOX box = {0, 0, 0, bytes, 1, 1};
    ID3D11DeviceContext_CopySubresourceRegion(g->context, (ID3D11Resource *)g->staging, 0, 0, 0, 0, (ID3D11Resource *)b->data, 0, &box);
    D3D11_MAPPED_SUBRESOURCE mapped;
    if (failed(ID3D11DeviceContext_Map(g->context, (ID3D11Resource *)g->staging, 0, D3D11_MAP_READ, 0, &mapped), "Map")) return 0;
    memcpy(out, mapped.pData, bytes);
    ID3D11DeviceContext_Unmap(g->context, (ID3D11Resource *)g->staging, 0);
    // A chip that was reset can still answer Map with stale memory.
    return !failed(ID3D11Device_GetDeviceRemovedReason(g->device), "device removed");
}

void madi_gfx_run(Device *g, ID3D11ComputeShader *shader, const uint32_t args[8], Buffer *const inputs[4], Buffer *const outputs[2], uint32_t x, uint32_t y) {
    ID3D11ShaderResourceView *in[4] = {0}, *no_in[4] = {0};
    ID3D11UnorderedAccessView *out[2] = {0}, *no_out[2] = {0};
    for (int i = 0; i < 4; ++i) if (inputs[i]) in[i] = inputs[i]->input;
    for (int i = 0; i < 2; ++i) if (outputs[i]) out[i] = outputs[i]->output;
    ID3D11DeviceContext_UpdateSubresource(g->context, (ID3D11Resource *)g->args, 0, NULL, args, 0, 0);
    ID3D11DeviceContext_CSSetShader(g->context, shader, NULL, 0);
    ID3D11DeviceContext_CSSetConstantBuffers(g->context, 0, 1, &g->args);
    ID3D11DeviceContext_CSSetShaderResources(g->context, 0, 4, in);
    ID3D11DeviceContext_CSSetUnorderedAccessViews(g->context, 0, 2, out, NULL);
    ID3D11DeviceContext_Dispatch(g->context, x, y, 1);
    // One buffer is written here and read by the next step: unbind it.
    ID3D11DeviceContext_CSSetShaderResources(g->context, 0, 4, no_in);
    ID3D11DeviceContext_CSSetUnorderedAccessViews(g->context, 0, 2, no_out, NULL);
}

void madi_gfx_flush(Device *g) { ID3D11DeviceContext_Flush(g->context); }
