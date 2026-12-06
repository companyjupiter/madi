#pragma once

namespace graphics {
using Linear = void (*)(int m, int n, int k, const float *x, const float *w,
                        float *out);
void select(Linear cpu);
bool try_linear(int m, int n, int k, const float *x, const float *w,
                float *out);
void report();
bool test_software_shader();
} // namespace graphics
