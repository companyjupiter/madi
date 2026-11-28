#include "windows_graphics.h"
#include "linear_shader.inc"
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cpuid.h>
#include <cstring>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <dxgi.h>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <sstream>
#include <stdexcept>
#include <vector>
#include <windows.h>
#include <wrl/client.h>

namespace graphics {
namespace {
using Microsoft::WRL::ComPtr;
using Clock = std::chrono::steady_clock;

void check(HRESULT hr, const char *operation) {
  if (FAILED(hr)) {
    std::ostringstream error;
    error << operation << " (HRESULT 0x" << std::hex
          << static_cast<unsigned>(hr) << ")";
    throw std::runtime_error(error.str());
  }
}

class Compute {
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  ComPtr<ID3D11ComputeShader> shader;
  ComPtr<ID3D11Buffer> shape;

  struct Buffer {
    UINT bytes = 0;
    ComPtr<ID3D11Buffer> data;
    ComPtr<ID3D11ShaderResourceView> input;
    ComPtr<ID3D11UnorderedAccessView> output;
  };
  Buffer xbuf, wbuf, ybuf, readback;

  void reserve(Buffer &b, UINT bytes, UINT bind) {
    if (b.bytes >= bytes)
      return;
    D3D11_BUFFER_DESC d{};
    d.ByteWidth = bytes;
    d.Usage = bind ? D3D11_USAGE_DEFAULT : D3D11_USAGE_STAGING;
    d.BindFlags = bind;
    d.CPUAccessFlags = bind ? 0 : D3D11_CPU_ACCESS_READ;
    d.MiscFlags = bind ? D3D11_RESOURCE_MISC_BUFFER_STRUCTURED : 0;
    d.StructureByteStride = bind ? sizeof(float) : 0;
    Buffer next;
    check(device->CreateBuffer(&d, nullptr, &next.data), "allocate matrix");
    if (bind == D3D11_BIND_SHADER_RESOURCE)
      check(device->CreateShaderResourceView(next.data.Get(), nullptr,
                                             &next.input),
            "matrix input view");
    if (bind == D3D11_BIND_UNORDERED_ACCESS)
      check(device->CreateUnorderedAccessView(next.data.Get(), nullptr,
                                              &next.output),
            "matrix output view");
    next.bytes = bytes;
    b = std::move(next);
  }

public:
  Compute(IDXGIAdapter *adapter, D3D_DRIVER_TYPE type, ID3DBlob *code) {
    D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
    check(D3D11CreateDevice(adapter, type, nullptr,
                            D3D11_CREATE_DEVICE_SINGLETHREADED, &level, 1,
                            D3D11_SDK_VERSION, &device, nullptr, &context),
          "create FL11 device");
    check(device->CreateComputeShader(code->GetBufferPointer(),
                                      code->GetBufferSize(), nullptr, &shader),
          "create compute shader");
    D3D11_BUFFER_DESC d{};
    d.ByteWidth = 16;
    d.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    check(device->CreateBuffer(&d, nullptr, &shape), "allocate shape");
    context->CSSetShader(shader.Get(), nullptr, 0);
    context->CSSetConstantBuffers(0, 1, shape.GetAddressOf());
  }

  void run(UINT m, UINT n, UINT k, const float *x, const float *w, float *out) {
    // These dimensions come only from the pinned encoder and the self-test.
    UINT xb = m * k * sizeof(float), wb = n * k * sizeof(float),
         yb = m * n * sizeof(float);
    reserve(xbuf, xb, D3D11_BIND_SHADER_RESOURCE);
    reserve(wbuf, wb, D3D11_BIND_SHADER_RESOURCE);
    reserve(ybuf, yb, D3D11_BIND_UNORDERED_ACCESS);
    reserve(readback, yb, 0);
    D3D11_BOX upload{0, 0, 0, xb, 1, 1};
    context->UpdateSubresource(xbuf.data.Get(), 0, &upload, x, 0, 0);
    upload.right = wb;
    context->UpdateSubresource(wbuf.data.Get(), 0, &upload, w, 0, 0);
    UINT dims[]{m, n, k, 0};
    context->UpdateSubresource(shape.Get(), 0, nullptr, dims, 0, 0);
    ID3D11ShaderResourceView *inputs[]{xbuf.input.Get(), wbuf.input.Get()};
    context->CSSetShaderResources(0, 2, inputs);
    context->CSSetUnorderedAccessViews(0, 1, ybuf.output.GetAddressOf(),
                                       nullptr);
    context->Dispatch((n + 63) / 64, (m + 63) / 64, 1);
    ID3D11ShaderResourceView *empty_inputs[2]{};
    ID3D11UnorderedAccessView *empty_output = nullptr;
    context->CSSetShaderResources(0, 2, empty_inputs);
    context->CSSetUnorderedAccessViews(0, 1, &empty_output, nullptr);
    D3D11_BOX copy{0, 0, 0, yb, 1, 1};
    context->CopySubresourceRegion(readback.data.Get(), 0, 0, 0, 0,
                                   ybuf.data.Get(), 0, &copy);
    D3D11_MAPPED_SUBRESOURCE mapped{};
    check(context->Map(readback.data.Get(), 0, D3D11_MAP_READ, 0, &mapped),
          "read GPU result");
    std::memcpy(out, mapped.pData, yb);
    context->Unmap(readback.data.Get(), 0);
    check(device->GetDeviceRemovedReason(), "graphics device status");
  }
};

ComPtr<ID3DBlob> compile_shader() {
  // Defer the optional compiler import until a compatible adapter is present.
  static const auto library = LoadLibraryExW(L"d3dcompiler_47.dll", nullptr,
                                             LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!library)
    throw std::runtime_error("system shader compiler unavailable");
  auto compile = reinterpret_cast<decltype(&D3DCompile)>(
      GetProcAddress(library, "D3DCompile"));
  if (!compile)
    throw std::runtime_error("D3DCompile unavailable");
  ComPtr<ID3DBlob> code, error;
  auto hr = compile(shader_source, sizeof(shader_source) - 1, "linear.hlsl",
                    nullptr, nullptr, "main", "cs_5_0",
                    D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &code, &error);
  if (FAILED(hr) && error)
    throw std::runtime_error(
        static_cast<const char *>(error->GetBufferPointer()));
  check(hr, "compile shader");
  return code;
}

struct Matrices {
  int m, n, k;
  std::vector<float> x, w, reference, result;
  Matrices(int rows, int cols, int depth)
      : m(rows), n(cols), k(depth), x(m * k), w(n * k), reference(m * n),
        result(m * n) {
    // Repeatable nonzero data with both signs. Include partial tiles and
    // cancellation so a stale, transposed or zero result cannot qualify.
    uint32_t seed = 107;
    for (auto *v : {&x, &w})
      for (auto &f : *v) {
        seed = seed * 1664525u + 1013904223u;
        f = (int(seed >> 16) - 32768) / 32768.f;
      }
  }
  bool matches() const {
    for (size_t i = 0; i < result.size(); ++i)
      if (!std::isfinite(result[i]) ||
          std::abs(reference[i] - result[i]) >
              .001f + .0001f * std::abs(reference[i]))
        return false;
    return true;
  }
  void dispatch(Compute &device) {
    device.run(m, n, k, x.data(), w.data(), result.data());
  }
};

void check_shape(Compute &device, const std::array<int, 3> &dims) {
  Matrices a(dims[0], dims[1], dims[2]);
  for (int i = 0; i < a.m; i++)
    for (int j = 0; j < a.n; j++)
      for (int l = 0; l < a.k; l++)
        a.reference[i * a.n + j] += a.x[i * a.k + l] * a.w[j * a.k + l];
  a.dispatch(device);
  if (!a.matches())
    throw std::runtime_error("matrix correctness check failed");
}

void self_test(Compute &device) {
  check_shape(device, {77, 91, 33});
  check_shape(device, {7, 11, 5});
}

template <class F> double median_ms(F fn) {
  std::array<double, 3> times{};
  fn(); // warm caches, shader JIT and reusable buffers
  for (auto &t : times) {
    auto start = Clock::now();
    fn();
    t = std::chrono::duration<double, std::milli>(Clock::now() - start).count();
  }
  std::sort(times.begin(), times.end());
  return times[1];
}
std::unique_ptr<Compute> active;
std::string selected, notes;
unsigned completed = 0;
std::string cpu_vendor() {
  unsigned a, b, c, d;
  if (!__get_cpuid(0, &a, &b, &c, &d))
    return "Unknown";
  char name[13]{};
  std::memcpy(name, &b, 4);
  std::memcpy(name + 4, &d, 4);
  std::memcpy(name + 8, &c, 4);
  return name;
}

std::string utf8(const wchar_t *s) {
  char bytes[512]{};
  return WideCharToMultiByte(CP_UTF8, 0, s, -1, bytes, sizeof(bytes), nullptr,
                             nullptr)
             ? bytes
             : "Unknown adapter";
}
} // namespace

void select(Linear cpu) try {
  ComPtr<IDXGIFactory1> factory;
  check(CreateDXGIFactory1(IID_PPV_ARGS(&factory)), "enumerate adapters");
  ComPtr<ID3DBlob> code;
  std::unique_ptr<Matrices> sample;
  double best_ms = 0;
  for (UINT i = 0;; ++i) {
    ComPtr<IDXGIAdapter1> adapter;
    auto found = factory->EnumAdapters1(i, &adapter);
    if (found == DXGI_ERROR_NOT_FOUND)
      break;
    check(found, "enumerate adapter");
    DXGI_ADAPTER_DESC1 desc{};
    check(adapter->GetDesc1(&desc), "read adapter");
    const auto name = utf8(desc.Description);
    if ((desc.Flags &
         (DXGI_ADAPTER_FLAG_SOFTWARE | DXGI_ADAPTER_FLAG_REMOTE)) ||
        (desc.VendorId != 0x8086 && desc.VendorId != 0x1002)) {
      notes += name + ": outside Intel/AMD hardware selection\n";
      continue;
    }
    try {
      if (!code)
        code = compile_shader();
      auto candidate = std::make_unique<Compute>(
          adapter.Get(), D3D_DRIVER_TYPE_UNKNOWN, code.Get());
      self_test(*candidate);
      if (!sample) {
        sample = std::make_unique<Matrices>(576, 1280, 1280);
        auto &s = *sample;
        auto cpu_ms = median_ms([&] {
          cpu(s.m, s.n, s.k, s.x.data(), s.w.data(), s.reference.data());
        });
        notes += "OpenBLAS calibration ms: " + std::to_string(cpu_ms) + "\n";
        best_ms = cpu_ms * .90; // allow margin for timing variation
      }
      auto gpu_ms = median_ms([&] { sample->dispatch(*candidate); });
      if (!sample->matches())
        throw std::runtime_error("encoder-scale correctness check failed");
      notes += name + " calibration ms (including transfers): " +
               std::to_string(gpu_ms) + "\n";
      if (gpu_ms < best_ms) {
        best_ms = gpu_ms;
        selected = name;
        active = std::move(candidate);
      }
    } catch (const std::exception &e) {
      notes += name + ": " + e.what() + "\n";
    }
  }
  if (!active)
    notes += "No qualifying faster hardware adapter.\n";
  report();
} catch (const std::exception &e) {
  notes += std::string(e.what()) + "\n";
  report();
}

bool try_linear(int m, int n, int k, const float *x, const float *w,
                float *out) {
  if (!active || m < 256 || n < 1024 || k < 1024)
    return false;
  try {
    active->run(m, n, k, x, w, out);
    if (++completed == 1)
      report();
    return true;
  } catch (const std::exception &e) {
    notes += selected + ": " + e.what() + "; continuing on CPU\n";
    active.reset();
    report();
    return false; // caller recomputes this entire product from original inputs
  }
}

void report() try {
  const auto status =
      "CPU vendor: " + cpu_vendor() + "\nBackend: " +
      (active ? "Direct3D 11 / " + selected : "CPU / OpenBLAS") +
      "\nCompleted GPU model operations: " + std::to_string(completed) + "\n" +
      notes;
  std::cerr << status;
  wchar_t local[32768];
  auto len = GetEnvironmentVariableW(L"LOCALAPPDATA", local, 32768);
  if (!len || len >= 32768)
    return;
  auto dir = std::filesystem::path(local) / L"Madi";
  std::filesystem::create_directories(dir);
  auto temp =
      dir / (L"graphics-" + std::to_wstring(GetCurrentProcessId()) + L".tmp");
  {
    std::ofstream f(temp, std::ios::binary);
    f << "\xef\xbb\xbf" << status;
    f.close();
    if (!f)
      return;
  }
  if (!MoveFileExW(temp.c_str(), (dir / L"graphics.txt").c_str(),
                   MOVEFILE_REPLACE_EXISTING))
    DeleteFileW(temp.c_str());
} catch (const std::exception
             &) { /* Diagnostics must never interrupt transcription. */
}

bool test_software_shader() try {
  auto code = compile_shader();
  Compute reference(nullptr, D3D_DRIVER_TYPE_WARP, code.Get());
  self_test(reference);
  check_shape(reference, {65, 1280, 1280});
  std::cout << "WARP shader self-test passed (software reference only)\n";
  return true;
} catch (const std::exception &e) {
  std::cerr << e.what() << "\n";
  return false;
}
} // namespace graphics
