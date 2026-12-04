#pragma once
#include <array>
#include <cstddef>

namespace hjwave {
constexpr size_t BandCount = 28;
bool normalize(const float* source, size_t count, std::array<double, BandCount>& output);
double now();
}
