// Madi large-v3-turbo CPU encoder and greedy decoder for the shipped Q8
// safetensors.
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <memory>
#include <numeric>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
#ifdef _WIN32
#include <windows.h>
#include "windows_graphics.h"

#else
#include <Accelerate/Accelerate.h>
#include <sys/resource.h>
#endif

using Vec = std::vector<float>;
constexpr int D = 1280, H = 64, Heads = 20, T = 1500, F = 5120, Vocab = 51866;
constexpr int RowMajor = 101, Normal = 111, Transpose = 112;
int thread_count = 4;
#ifdef _WIN32
using Gemm = void (*)(int, int, int, int64_t, int64_t, int64_t, float,
                      const float *, int64_t, const float *, int64_t, float,
                      float *, int64_t);
Gemm win_gemm = nullptr;
void init_blas(const wchar_t *path) {
  auto dll = LoadLibraryExW(path, nullptr,
                            LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR |
                                LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (!dll)
    throw std::runtime_error("OpenBLAS load failed " +
                             std::to_string(GetLastError()));
  win_gemm =
      reinterpret_cast<Gemm>(GetProcAddress(dll, "scipy_cblas_sgemm64_"));
  auto set_threads = reinterpret_cast<void (*)(int)>(
      GetProcAddress(dll, "scipy_openblas_set_num_threads64_"));
  if (!win_gemm || !set_threads)
    throw std::runtime_error("OpenBLAS API missing");
  set_threads(thread_count);
}
#else
void init_blas(const wchar_t *) {}
#endif
void gemm(int tb, int m, int n, int k, const float *a, int lda, const float *b,
          int ldb, float *c, int ldc) {
#ifdef _WIN32
  win_gemm(RowMajor, Normal, tb, m, n, k, 1.f, a, lda, b, ldb, 0.f, c, ldc);
#else
  cblas_sgemm(CblasRowMajor, CblasNoTrans, static_cast<CBLAS_TRANSPOSE>(tb), m,
              n, k, 1.f, a, lda, b, ldb, 0.f, c, ldc);
#endif
}
template <class Fn> void parallel(int count, const Fn &job) {
  if (count < 256 || thread_count == 1) {
    job(0, count);
    return;
  }
  std::vector<std::thread> threads;
  for (int i = 1; i < thread_count; i++)
    threads.emplace_back(job, count * i / thread_count,
                         count * (i + 1) / thread_count);
  job(0, count / thread_count);
  for (auto &th : threads)
    th.join();
}
extern "C" uint64_t madi_tensor_bytes(const char *key, bool is_half);
extern "C" bool madi_read_tensor(const char *key, void *dest, uint64_t size);
struct Weights {
  std::array<float, 65536> half{};
  Weights() {
    for (unsigned i = 0; i < half.size(); i++) {
      unsigned e = (i >> 10) & 31, frac = i & 1023;
      float magnitude = e == 0 ? std::ldexp(float(frac), -24)
                               : std::ldexp(float(frac + 1024), int(e) - 25);
      if (e == 31)
        magnitude = frac ? std::numeric_limits<float>::quiet_NaN()
                         : std::numeric_limits<float>::infinity();
      half[i] = (i & 32768) ? -magnitude : magnitude;
    }
  }
  template <class E>
  std::vector<E> raw(const std::string &key, const std::string &type) {
    const auto bytes = madi_tensor_bytes(key.c_str(), type == "F16");
    if (!bytes || bytes % sizeof(E))
      throw std::runtime_error("missing model tensor: " + key);
    std::vector<E> data(bytes / sizeof(E));
    if (!madi_read_tensor(key.c_str(), data.data(), bytes))
      throw std::runtime_error("model read failed: " + key);
    return data;
  }
  Vec read(const std::string &key) {
    if (madi_tensor_bytes(key.c_str(), true)) {
      auto h = raw<uint16_t>(key, "F16");
      Vec out(h.size());
      for (size_t i = 0; i < h.size(); i++)
        out[i] = half[h[i]];
      return out;
    }
    auto q = raw<int8_t>(key + ".qs", "I8");
    auto s = raw<uint16_t>(key + ".scales", "F16");
    if (s.size() * 32 != q.size())
      throw std::runtime_error("bad Q8 scale count");
    Vec out(q.size());
    parallel(int(s.size()), [&](int lo, int hi) {
      for (int b = lo; b < hi; b++) {
        float scale = half[s[b]];
        for (int j = 0; j < 32; j++)
          out[size_t(b) * 32 + j] = q[size_t(b) * 32 + j] * scale;
      }
    });
    return out;
  }
};
Vec linear(const Vec &x, const Vec &w, int n) {
  int k = int(w.size() / n), m = int(x.size() / k);
  if (size_t(m) * k != x.size())
    throw std::runtime_error("linear shape");
  Vec y(size_t(m) * n);
#ifdef _WIN32
  if (graphics::try_linear(m,n,k,x.data(),w.data(),y.data())) return y;
#endif
  gemm(Transpose, m, n, k, x.data(), k, w.data(), k, y.data(), n);
  return y;
}
void bias(Vec &x, const Vec &b) {
  int d = int(b.size()), m = int(x.size() / d);
  parallel(m, [&](int lo, int hi) {
    for (int i = lo; i < hi; i++)
      for (int j = 0; j < d; j++)
        x[size_t(i) * d + j] += b[j];
  });
}
void add(Vec &x, const Vec &y) {
  if (x.size() != y.size())
    throw std::runtime_error("residual shape");
  for (size_t i = 0; i < x.size(); i++)
    x[i] += y[i];
}
Vec norm(const Vec &x, const Vec &gain, const Vec &b) {
  int m = int(x.size() / D);
  Vec y(x.size());
  parallel(m, [&](int lo, int hi) {
    for (int i = lo; i < hi; i++) {
      const float *row = x.data() + size_t(i) * D;
      float sum = 0, var = 0;
      for (int j = 0; j < D; j++)
        sum += row[j];
      float mean = sum / D;
      for (int j = 0; j < D; j++) {
        float v = row[j] - mean;
        var += v * v;
      }
      float inv = 1.f / std::sqrt(var / D + 1e-5f);
      for (int j = 0; j < D; j++)
        y[size_t(i) * D + j] = (row[j] - mean) * inv * gain[j] + b[j];
    }
  });
  return y;
}
void gelu(Vec &x) {
  parallel(int(x.size()), [&](int lo, int hi) {
    for (int i = lo; i < hi; i++)
      x[i] = 0.5f * x[i] * std::erfc(-0.7071067811865475f * x[i]);
  });
}
Vec conv(const Vec &x, int channels, int frames, int stride, const Vec &w,
         const Vec &b) {
  int out_frames = (frames + stride - 1) / stride, k = channels * 3;
  Vec cols(size_t(out_frames) * k);
  parallel(out_frames, [&](int lo, int hi) {
    for (int row = lo; row < hi; row++)
      for (int ch = 0; ch < channels; ch++)
        for (int j = 0; j < 3; j++) {
          int src = row * stride + j - 1;
          if (src >= 0 && src < frames)
            cols[size_t(row) * k + ch * 3 + j] = x[size_t(src) * channels + ch];
        }
  });
  Vec y = linear(cols, w, D);
  bias(y, b);
  gelu(y);
  return y;
}
Vec attention(const Vec &q, const Vec &k, const Vec &v, float *planes = nullptr,
              int layer = -1, int position = 0) {
  int nq = int(q.size() / D), nk = int(k.size() / D);
  Vec scores(size_t(nq) * nk), y(q.size());
  for (int h = 0; h < Heads; h++) {
    gemm(Transpose, nq, nk, H, q.data() + h * H, D, k.data() + h * H, D,
         scores.data(), nk);
    parallel(nq, [&](int lo, int hi) {
      for (int i = lo; i < hi; i++) {
        float *p = scores.data() + size_t(i) * nk;
        float mx = *std::max_element(p, p + nk), s = 0;
        for (int j = 0; j < nk; j++) {
          p[j] = std::exp((p[j] - mx) * 0.125f);
          s += p[j];
        }
        float inv = 1.f / s;
        for (int j = 0; j < nk; j++)
          p[j] *= inv;
      }
    });
    if (planes) {
      constexpr std::array<std::pair<int, int>, 6> alignment_heads = {
          {{2, 4}, {2, 11}, {3, 3}, {3, 6}, {3, 11}, {3, 14}}};
      for (size_t plane = 0; plane < alignment_heads.size(); plane++) {
        if (alignment_heads[plane] == std::make_pair(layer, h))
          std::copy_n(scores.begin(), nk,
                      planes + (plane * 448 + position) * T);
      }
    }
    gemm(Normal, nq, H, nk, scores.data(), nk, v.data() + h * H, D,
         y.data() + h * H, D);
  }
  return y;
}
template <class Get>
Vec project(const Vec &x, Get &&get, const std::string &key, int width,
            bool has_bias = true) {
  Vec y = linear(x, get(key + ".weight"), width);
  if (has_bias)
    bias(y, get(key + ".bias"));
  return y;
}
template <class Get>
Vec layer_norm(const Vec &x, Get &&get, const std::string &key) {
  return norm(x, get(key + ".weight"), get(key + ".bias"));
}
Vec encoder(Weights &w, const float *mel, int context) {

  Vec frame_major(3000 * 128);
  for (int t = 0; t < 3000; t++)
    for (int c = 0; c < 128; c++)
      frame_major[size_t(t) * 128 + c] = mel[c * 3000 + t];
  Vec x = conv(frame_major, 128, 3000, 1, w.read("model.encoder.conv1.weight"),
               w.read("model.encoder.conv1.bias"));
  x = conv(x, D, 3000, 2, w.read("model.encoder.conv2.weight"),
           w.read("model.encoder.conv2.bias"));
  add(x, w.read("model.encoder.embed_positions.weight"));
  x.resize(size_t(context) * D);
  for (int layer = 0; layer < 32; layer++) {
    std::string pre = "model.encoder.layers." + std::to_string(layer) + ".";
    auto get = [&](const std::string &key) { return w.read(pre + key); };

    Vec n = layer_norm(x, get, "self_attn_layer_norm");
    Vec q = project(n, get, "self_attn.q_proj", D),
        k = project(n, get, "self_attn.k_proj", D, false),
        v = project(n, get, "self_attn.v_proj", D);

    Vec att = attention(q, k, v);
    add(x, project(att, get, "self_attn.out_proj", D));
    n = layer_norm(x, get, "final_layer_norm");
    Vec hidden = project(n, get, "fc1", F);
    gelu(hidden);
    add(x, project(hidden, get, "fc2", D));
  }
  return norm(x, w.read("model.encoder.layer_norm.weight"),
              w.read("model.encoder.layer_norm.bias"));
}

struct Decoder {
  Weights &w;
  std::map<std::string, Vec> cache;
  std::array<Vec, 4> self_k, self_v, cross_k, cross_v;
  const Vec &get(const std::string &key) {
    auto it = cache.find(key);
    if (it != cache.end())
      return it->second;
    return cache.emplace(key, w.read("model.decoder." + key)).first->second;
  }
  Decoder(Weights &weights) : w(weights) {}
  void begin_chunk(const Vec &states) {
    for (Vec &k : self_k)
      k.clear();
    for (Vec &v : self_v)
      v.clear();
    for (int l = 0; l < 4; l++) {
      auto read = [&](const std::string &key) -> const Vec & {
        return get("layers." + std::to_string(l) + ".encoder_attn." + key);
      };
      cross_k[l] = project(states, read, "k_proj", D, false);
      cross_v[l] = project(states, read, "v_proj", D);
    }
  }
  Vec step(int token, int pos, bool need_logits, float *planes) {
    auto &emb = get("embed_tokens.weight");
    auto &pe = get("embed_positions.weight");
    Vec x(D);
    for (int i = 0; i < D; i++)
      x[i] = emb[size_t(token) * D + i] + pe[size_t(pos) * D + i];
    for (int l = 0; l < 4; l++) {
      auto get_layer = [&](const std::string &key) -> const Vec & {
        return get("layers." + std::to_string(l) + "." + key);
      };
      Vec n = layer_norm(x, get_layer, "self_attn_layer_norm");
      Vec q = project(n, get_layer, "self_attn.q_proj", D);
      Vec k = project(n, get_layer, "self_attn.k_proj", D, false),
          v = project(n, get_layer, "self_attn.v_proj", D);
      self_k[l].insert(self_k[l].end(), k.begin(), k.end());
      self_v[l].insert(self_v[l].end(), v.begin(), v.end());
      add(x, project(attention(q, self_k[l], self_v[l]), get_layer,
                     "self_attn.out_proj", D));
      n = layer_norm(x, get_layer, "encoder_attn_layer_norm");
      q = project(n, get_layer, "encoder_attn.q_proj", D);
      add(x, project(attention(q, cross_k[l], cross_v[l], planes, l, pos),
                     get_layer, "encoder_attn.out_proj", D));
      n = layer_norm(x, get_layer, "final_layer_norm");
      Vec hidden = project(n, get_layer, "fc1", F);
      gelu(hidden);
      add(x, project(hidden, get_layer, "fc2", D));
    }
    return need_logits ? linear(norm(x, get("layer_norm.weight"),
                                     get("layer_norm.bias")),
                                emb, Vocab)
                       : Vec();
  }
};
// One child owns one file. Reuse decoder weights across its 30-second windows.
static std::unique_ptr<Weights> model;
static std::unique_ptr<Decoder> decoder;
extern "C" bool madi_cpu_init(const wchar_t *library) try {
  thread_count =
      std::max(1, std::min(4, int(std::thread::hardware_concurrency())));
  init_blas(library);
#ifdef _WIN32
  graphics::select([](int m, int n, int k, const float *x, const float *w, float *out) {
    gemm(Transpose,m,n,k,x,k,w,k,out,n);
  });
#endif
  model = std::make_unique<Weights>();
  decoder = std::make_unique<Decoder>(*model);
  return true;
} catch (const std::exception &e) {
  std::cerr << e.what() << "\n";
  return false;
}

extern "C" int madi_cpu_decode(const float *mel, int context,
                               uint32_t *language, const uint32_t *suppress,
                               size_t n_suppress, uint32_t *ids,
                               float *confidence, float *planes,
                               float *encoder_ms) try {
  const auto start = std::chrono::steady_clock::now();
  auto states = encoder(*model, mel, context);
  *encoder_ms = std::chrono::duration<float, std::milli>(
                    std::chrono::steady_clock::now() - start)
                    .count();
  decoder->begin_chunk(states);
  ids[0] = 50258;
  ids[2] = 50360;
  ids[3] = 50364;
  auto first = decoder->step(ids[0], 0, *language == 0, planes);
  if (*language == 0)
    *language = uint32_t(
        std::max_element(first.begin() + 50259, first.begin() + 50359) -
        first.begin());
  ids[1] = *language;
  for (int pos = 1; pos < 447; pos++) {
    Vec logits = decoder->step(ids[pos], pos, pos >= 3, planes);
    if (pos < 3)
      continue;
    std::fill(logits.begin() + 50258, logits.end(),
              -std::numeric_limits<float>::infinity());
    for (size_t j = 0; j < n_suppress; j++)
      if (suppress[j] < Vocab)
        logits[suppress[j]] = -std::numeric_limits<float>::infinity();
    if (pos == 3) {
      logits[220] = -INFINITY;
      logits[50257] = -INFINITY;
    }
    if (pos >= 6 && ids[pos] == ids[pos - 1] && ids[pos] == ids[pos - 2])
      logits[ids[pos]] = -INFINITY;
    auto best = std::max_element(logits.begin(), logits.end());
    const auto next = uint32_t(best - logits.begin());
    if (next == 50257)
      return pos - 3;
    float denom = 0;
    for (float x : logits)
      denom += std::exp(x - *best);
    ids[pos + 1] = next;
    confidence[pos + 1] = 1.f / denom;
  }
  throw std::runtime_error("decoder context exhausted");
} catch (const std::exception &e) {
  std::cerr << e.what() << "\n";
  return -1;
}

#ifdef _WIN32
extern "C" bool madi_test_shader() { return graphics::test_software_shader(); }
extern "C" void madi_graphics_report() { graphics::report(); }
#endif
