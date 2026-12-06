// X6100Kit: the few liquid-dsp (MIT) functions the 1KO125 firmware's CW
// decoder uses, written again after liquid-dsp's sources (nco.proto.c,
// firfilt.proto.c, firdes.c, windows.c, window.proto.c), header-only C++:
// windowf / windowcf (the last N samples, oldest first), a forward FFT of
// any size, liquid_hann, a numerically controlled oscillator with its
// phase-locked loop (32-bit phase, alpha = bandwidth, beta = sqrt(alpha)),
// and a Kaiser-windowed FIR filter (liquid_firdes_kaiser). sin/cos come
// from the math library, not liquid's 1024-entry table.
#pragma once

#include <cmath>
#include <complex>
#include <cstdint>
#include <vector>

#define LIQUID_OK 0
#define LIQUID_FFT_FORWARD (+1)
#define LIQUID_NCO 0

namespace liquid_shim {

template <typename T> struct window {
    std::vector<T> buf;    // 2 N, so the last N are contiguous
    size_t n = 0, pos = 0;
    explicit window(size_t len) : buf(2 * len), n(len), pos(0) {}
    void push(T v) {
        buf[pos] = v;
        buf[pos + n] = v;
        pos = (pos + 1) % n;
    }
    T *read() { return buf.data() + pos; }
    void reset() {
        std::fill(buf.begin(), buf.end(), T{});
        pos = 0;
    }
};

struct fft_plan {
    size_t n;
    std::complex<float> *in, *out;
    std::vector<std::complex<float>> tw;
    bool pow2;
    fft_plan(size_t len, std::complex<float> *x, std::complex<float> *y) : n(len), in(x), out(y), tw(len) {
        for (size_t k = 0; k < n; k++) tw[k] = std::polar(1.0f, -2.0f * static_cast<float>(M_PI) * k / n);
        pow2 = n && !(n & (n - 1));
    }
    void execute() {
        if (!pow2) {
            for (size_t k = 0; k < n; k++) {
                std::complex<float> s{};
                for (size_t t = 0; t < n; t++) s += in[t] * tw[(k * t) % n];
                out[k] = s;
            }
            return;
        }
        // Iterative radix-2, bit-reversed copy first.
        size_t bits = 0;
        while ((size_t(1) << bits) < n) bits++;
        for (size_t i = 0; i < n; i++) {
            size_t r = 0;
            for (size_t b = 0; b < bits; b++) r |= ((i >> b) & 1) << (bits - 1 - b);
            out[r] = in[i];
        }
        for (size_t len = 2; len <= n; len <<= 1) {
            size_t step = n / len;
            for (size_t i = 0; i < n; i += len) {
                for (size_t j = 0; j < len / 2; j++) {
                    std::complex<float> u = out[i + j], v = out[i + j + len / 2] * tw[j * step];
                    out[i + j] = u + v;
                    out[i + j + len / 2] = u - v;
                }
            }
        }
    }
};

struct nco {
    uint32_t theta = 0, d_theta = 0;
    float alpha = 0.1f, beta = std::sqrt(0.1f);
    static uint32_t constrain(float t) {
        double x = t;
        while (x >= 2 * M_PI) x -= 2 * M_PI;
        while (x < 0) x += 2 * M_PI;
        return static_cast<uint32_t>((x / (2 * M_PI)) * 4294967295.0);
    }
    float phase() const { return 2.0f * static_cast<float>(M_PI) * static_cast<float>(theta) / 4294967296.0f; }
};

struct firfilt {
    std::vector<float> h;
    window<std::complex<float>> w;
    float scale = 1.0f;
    firfilt(std::vector<float> taps) : h(std::move(taps)), w(h.size()) {}
};

inline float besseli0(float z) {
    // Power series, enough terms for the Kaiser betas used here.
    double sum = 1, term = 1, x = z / 2.0;
    for (int k = 1; k < 64; k++) {
        term *= (x / k) * (x / k);
        sum += term;
        if (term < 1e-12 * sum) break;
    }
    return static_cast<float>(sum);
}

inline float kaiser_beta(float as) {
    as = std::fabs(as);
    float beta = as > 50 ? 0.1102f * (as - 8.7f) : as > 21 ? 0.5842f * std::pow(as - 21, 0.4f) + 0.07886f * (as - 21) : 0;
    return as > 110 ? beta * 1.02f : beta;
}

inline float sinc(float x) {
    if (std::fabs(x) < 0.01f)
        return std::cos(static_cast<float>(M_PI) * x / 2) * std::cos(static_cast<float>(M_PI) * x / 4) *
               std::cos(static_cast<float>(M_PI) * x / 8);
    return std::sin(static_cast<float>(M_PI) * x) / (static_cast<float>(M_PI) * x);
}

} // namespace liquid_shim

typedef liquid_shim::window<float> *windowf;
typedef liquid_shim::window<std::complex<float>> *windowcf;
typedef liquid_shim::fft_plan *fftplan;
typedef liquid_shim::nco *nco_crcf;
typedef liquid_shim::firfilt *firfilt_crcf;
typedef int liquid_ncotype;

inline windowf windowf_create(size_t n) { return new liquid_shim::window<float>(n); }
inline void windowf_destroy(windowf w) { delete w; }
inline void windowf_push(windowf w, float v) { w->push(v); }
inline int windowf_read(windowf w, float **p) { *p = w->read(); return LIQUID_OK; }
inline void windowf_reset(windowf w) { w->reset(); }

inline windowcf windowcf_create(size_t n) { return new liquid_shim::window<std::complex<float>>(n); }
inline void windowcf_destroy(windowcf w) { delete w; }
inline void windowcf_push(windowcf w, std::complex<float> v) { w->push(v); }
inline int windowcf_read(windowcf w, std::complex<float> **p) { *p = w->read(); return LIQUID_OK; }
inline void windowcf_reset(windowcf w) { w->reset(); }

inline fftplan fft_create_plan(size_t n, std::complex<float> *x, std::complex<float> *y, int, int) {
    return new liquid_shim::fft_plan(n, x, y);
}
inline void fft_destroy_plan(fftplan p) { delete p; }
inline void fft_execute(fftplan p) { p->execute(); }

inline float liquid_hann(unsigned int i, unsigned int n) {
    return 0.5f - 0.5f * std::cos((2 * static_cast<float>(M_PI) * static_cast<float>(i)) / static_cast<float>(n - 1));
}

inline nco_crcf nco_crcf_create(liquid_ncotype) { return new liquid_shim::nco(); }
inline void nco_crcf_destroy(nco_crcf q) { delete q; }
inline void nco_crcf_reset(nco_crcf q) {
    q->theta = 0;
    q->d_theta = 0;
}
inline void nco_crcf_set_frequency(nco_crcf q, float f) { q->d_theta = liquid_shim::nco::constrain(f); }
inline void nco_crcf_set_phase(nco_crcf q, float p) { q->theta = liquid_shim::nco::constrain(p); }
inline float nco_crcf_get_phase(nco_crcf q) { return q->phase(); }
inline float nco_crcf_get_frequency(nco_crcf q) {
    float d = 2.0f * static_cast<float>(M_PI) * static_cast<float>(q->d_theta) / 4294967296.0f;
    return d > static_cast<float>(M_PI) ? d - 2.0f * static_cast<float>(M_PI) : d;
}
inline void nco_crcf_step(nco_crcf q) { q->theta += q->d_theta; }
inline void nco_crcf_sincos(nco_crcf q, float *s, float *c) {
    float p = q->phase();
    *s = std::sin(p);
    *c = std::cos(p);
}
inline void nco_crcf_pll_set_bandwidth(nco_crcf q, float bw) {
    q->alpha = bw;
    q->beta = std::sqrt(bw);
}
inline void nco_crcf_pll_step(nco_crcf q, float dphi) {
    q->d_theta += liquid_shim::nco::constrain(dphi * q->alpha);
    q->theta += liquid_shim::nco::constrain(dphi * q->beta);
}

inline firfilt_crcf firfilt_crcf_create_kaiser(unsigned int n, float fc, float as, float mu) {
    std::vector<float> h(n);
    float beta = liquid_shim::kaiser_beta(as), b = liquid_shim::besseli0(beta);
    for (unsigned int i = 0; i < n; i++) {
        float t = static_cast<float>(i) - static_cast<float>(n - 1) / 2 + mu;
        float r = 2.0f * (static_cast<float>(i) - static_cast<float>(n - 1) / 2) / static_cast<float>(n - 1);
        h[i] = liquid_shim::sinc(2.0f * fc * t) * liquid_shim::besseli0(beta * std::sqrt(std::max(0.0f, 1 - r * r))) / b;
    }
    return new liquid_shim::firfilt(std::move(h));
}
inline void firfilt_crcf_destroy(firfilt_crcf q) { delete q; }
inline void firfilt_crcf_set_scale(firfilt_crcf q, float s) { q->scale = s; }
inline void firfilt_crcf_reset(firfilt_crcf q) { q->w.reset(); }
inline void firfilt_crcf_push(firfilt_crcf q, std::complex<float> x) { q->w.push(x); }
/// y = scale · Σ h[k] x[n − k]: the window holds the last samples oldest
/// first, so h runs backwards over it.
inline void firfilt_crcf_execute(firfilt_crcf q, std::complex<float> *y) {
    const std::complex<float> *x = q->w.read();
    size_t n = q->h.size();
    std::complex<float> s{};
    for (size_t k = 0; k < n; k++) s += q->h[k] * x[n - 1 - k];
    *y = s * q->scale;
}
