#include "AudioSpectrumMath.h"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <vector>

namespace hjwave {
double now() {
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
bool normalize(const float* source, size_t count, std::array<double, BandCount>& output) {
    if (!source || count == 0) return false;
    std::vector<double> values(count);
    for (size_t i = 0; i < count; ++i) {
        const double x = source[i];
        if (!std::isfinite(x) || x < -300 || x > 1) return false;
        values[i] = std::clamp((x + 70) / 64, 0.0, 1.0);
    }
    if (count == BandCount) {
        std::copy(values.begin(), values.end(), output.begin());
        return true;
    }
    auto sample = [&](double p) {
        p = std::clamp(p, 0.0, double(count - 1));
        auto lo = size_t(std::floor(p));
        return values[lo] + (values[std::min(lo + 1, count - 1)] - values[lo]) * (p - lo);
    };
    const double low = std::log(80.0), span = std::log(8000.0) - low;
    for (size_t b = 0; b < BandCount; ++b) {
        auto position = [&](double x) { return std::exp(low + span * x / BandCount) / 8000 * (count - 1); };
        const auto lo = size_t(std::ceil(position(b)));
        const auto hi = std::min(count - 1, size_t(std::floor(position(b + 1))));
        if (count < BandCount || hi < lo) {
            output[b] = sample(position(b + 0.5));
        } else {
            std::vector<double> window(values.begin() + lo, values.begin() + hi + 1);
            double sum = 0;
            for (double x : window) sum += x * x;
            std::sort(window.begin(), window.end());
            const auto p80 = size_t(std::ceil(window.size() * 0.8)) - 1;
            output[b] = std::clamp(0.7 * std::sqrt(sum / window.size()) + 0.3 * window[p80], 0.0, 1.0);
        }
    }
    return true;
}
}
