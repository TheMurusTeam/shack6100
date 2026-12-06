// X6100Kit: C API over cw::CwReceiver (CWLib.h).
#include "CWLib.h"
#include "cw_receiver.h"

#include <vector>

struct cwlib_rx {
    cw::CwReceiver rx;
    std::vector<float> scratch;
    cwlib_rx(cwlib_text_fn text, cwlib_onoff_fn onoff, void *user)
        : rx([text, user](const char *s) { if (text) text(s, user); },
             [onoff, user](bool on) { if (onoff) onoff(on ? 1 : 0, user); }) {}
};

extern "C" {

float cwlib_sample_rate(void) { return cw::CwReceiver::SAMPLE_RATE; }

cwlib_rx *cwlib_create(cwlib_text_fn text, cwlib_onoff_fn onoff, void *user) {
    return new cwlib_rx(text, onoff, user);
}

void cwlib_destroy(cwlib_rx *rx) { delete rx; }

void cwlib_process(cwlib_rx *rx, const float *samples, size_t n) {
    rx->scratch.assign(samples, samples + n);
    rx->rx.process_audio_frame(n, rx->scratch.data());
}

float cwlib_wpm(const cwlib_rx *rx) { return rx->rx.get_measured_wpm(); }
float cwlib_tone(const cwlib_rx *rx) { return rx->rx.get_tone_freq(); }
void cwlib_set_threshold(cwlib_rx *rx, float db) { rx->rx.change_threshold(db); }
void cwlib_set_band(cwlib_rx *rx, float hpf_hz, float lpf_hz) {
    rx->rx.change_hpf_hz(hpf_hz);
    rx->rx.change_lpf_hz(lpf_hz);
}

}
