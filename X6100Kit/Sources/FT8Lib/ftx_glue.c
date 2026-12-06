/*
 *  ftx_glue.c - X6100Kit's interface to ft8_lib (Karlis Goba, MIT).
 *
 *  One slot of audio in, the decoded messages out; text in, the tones out.
 *  FT2 (IU8LMC) is FT4 with a 24 ms symbol and a 3.75 s slot: ft8_lib
 *  decodes and encodes it as FT4, on a waterfall built with the shorter
 *  symbol (as the 1KO125 firmware does, ft8/ft2.h).
 *
 *  The callsign hash table (for <...> calls) is shared by all decoders:
 *  ft8_lib's hash interface has no context. Use from one queue at a time.
 *
 *  Copyright (C) 2026 TheMurusTeam. MIT, like ft8_lib.
 */

#include "include/FT8Lib.h"

#include <common/monitor.h>
#include <ft8/constants.h>
#include <ft8/decode.h>
#include <ft8/encode.h>
#include <ft8/message.h>

#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FREQ_OSR       2
#define TIME_OSR       2
#define MIN_SCORE      10
#define MAX_CANDIDATES 200
#define MAX_DECODED    100

/* One lock for everything here: the hash table is shared by decoding (on
 * the decode queue) and encoding (on the main thread). */
static pthread_mutex_t glue_lock = PTHREAD_MUTEX_INITIALIZER;

/* ---- Callsign hash table (as ft8_lib's demo) ---------------------------- */

#define HASHTABLE_SIZE 256

static struct {
    char callsign[12];
    uint32_t hash; /* 8 MSBs: age in slots; 22 LSBs: hash */
} hashtable[HASHTABLE_SIZE];

static void hashtable_add(const char *callsign, uint32_t hash) {
    uint16_t hash10 = (hash >> 12) & 0x3FFu;
    int i = (hash10 * 23) % HASHTABLE_SIZE;
    int probes = 0;
    while (hashtable[i].callsign[0] != '\0' && probes < HASHTABLE_SIZE) {
        if ((hashtable[i].hash & 0x3FFFFFu) == hash && strcmp(hashtable[i].callsign, callsign) == 0) {
            hashtable[i].hash &= 0x3FFFFFu; /* seen again: age 0 */
            return;
        }
        i = (i + 1) % HASHTABLE_SIZE;
        probes++;
    }
    if (probes >= HASHTABLE_SIZE) return;
    strncpy(hashtable[i].callsign, callsign, 11);
    hashtable[i].callsign[11] = '\0';
    hashtable[i].hash = hash;
}

static bool hashtable_lookup(ftx_callsign_hash_type_t type, uint32_t hash, char *callsign) {
    uint8_t shift = (type == FTX_CALLSIGN_HASH_10_BITS) ? 12 : (type == FTX_CALLSIGN_HASH_12_BITS ? 10 : 0);
    uint16_t hash10 = (hash >> (12 - shift)) & 0x3FFu;
    int i = (hash10 * 23) % HASHTABLE_SIZE;
    int probes = 0;
    while (hashtable[i].callsign[0] != '\0' && probes < HASHTABLE_SIZE) {
        if (((hashtable[i].hash & 0x3FFFFFu) >> shift) == hash) {
            strcpy(callsign, hashtable[i].callsign);
            return true;
        }
        i = (i + 1) % HASHTABLE_SIZE;
        probes++;
    }
    callsign[0] = '\0';
    return false;
}

static ftx_callsign_hash_interface_t hash_if = {
    .lookup_hash = hashtable_lookup,
    .save_hash = hashtable_add,
};

static void hashtable_age_locked(int max_age) {
    for (int i = 0; i < HASHTABLE_SIZE; i++) {
        if (hashtable[i].callsign[0] == '\0') continue;
        uint8_t age = (uint8_t)(hashtable[i].hash >> 24);
        if (age > max_age) {
            hashtable[i].callsign[0] = '\0';
            hashtable[i].hash = 0;
        } else {
            hashtable[i].hash = (((uint32_t)age + 1u) << 24) | (hashtable[i].hash & 0x3FFFFFu);
        }
    }
}

static void hashtable_remember_locked(const char *callsign) {
    /* Encoding a message with the call saves its hash. */
    ftx_message_t msg;
    char text[40];
    snprintf(text, sizeof(text), "CQ %s", callsign);
    ftx_message_encode(&msg, &hash_if, text);
}

/* ---- Protocol parameters ------------------------------------------------- */

static ftx_protocol_t lib_protocol(int p) { return p == FTX_FT8 ? FTX_PROTOCOL_FT8 : FTX_PROTOCOL_FT4; }

float ftx_symbol_period(int p) {
    switch (p) {
    case FTX_FT8: return FT8_SYMBOL_PERIOD;
    case FTX_FT4: return FT4_SYMBOL_PERIOD;
    default: return 0.024f;
    }
}

float ftx_slot_time(int p) {
    switch (p) {
    case FTX_FT8: return FT8_SLOT_TIME;
    case FTX_FT4: return FT4_SLOT_TIME;
    default: return 3.75f;
    }
}

int ftx_num_tones(int p) { return p == FTX_FT8 ? FT8_NN : FT4_NN; }

/* ---- Decoding ------------------------------------------------------------ */

/* The noise in one bin: the median of the whole waterfall (most of it is
 * noise), in linear power. */
static double noise_power(const ftx_waterfall_t *wf) {
    unsigned long hist[256] = {0}, total = 0;
    size_t n = (size_t)wf->num_blocks * wf->block_stride;
    for (size_t i = 0; i < n; i++) hist[wf->mag[i]]++;
    total = n;
    if (total == 0) return 0;
    unsigned long acc = 0;
    int median = 0;
    for (int v = 0; v < 256; v++) {
        acc += hist[v];
        if (acc * 2 >= total) {
            median = v;
            break;
        }
    }
    /* The median of the power of noise is ln 2 of its mean. */
    return pow(10.0, WF_ELEM_MAG((WF_ELEM_T)median) / 10.0) / 0.6931;
}

/* SNR in 2500 Hz, as WSJT-X shows it: the power in the tone of each
 * symbol against the noise in one bin, scaled from the bin width
 * (1 / symbol period) to 2500 Hz. */
static float message_snr(const monitor_t *mon, const ftx_candidate_t *cand, const ftx_message_t *msg, int p,
                         double noise) {
    const ftx_waterfall_t *wf = &mon->wf;
    uint8_t tones[FT4_NN > FT8_NN ? FT4_NN : FT8_NN];
    int nn;
    if (p == FTX_FT8) {
        ft8_encode(msg->payload, tones);
        nn = FT8_NN;
    } else {
        ft4_encode(msg->payload, tones);
        nn = FT4_NN;
    }
    double sig = 0;
    int nsig = 0;
    for (int i = 0; i < nn; i++) {
        int block = cand->time_offset + i;
        int bin = cand->freq_offset + tones[i];
        if (block < 0 || block >= wf->num_blocks || bin < 0 || bin >= wf->num_bins) continue;
        const WF_ELEM_T *p8 = wf->mag + block * wf->block_stride + cand->time_sub * wf->freq_osr * wf->num_bins +
                              cand->freq_sub * wf->num_bins + bin;
        sig += pow(10.0, WF_ELEM_MAG(*p8) / 10.0);
        nsig++;
    }
    if (nsig == 0 || noise <= 0) return -30;
    double s = sig / nsig - noise;
    double snr = 10.0 * log10(fmax(s, noise * 1e-4) / noise) + 10.0 * log10((1.0 / ftx_symbol_period(p)) / 2500.0);
    if (snr < -30) snr = -30;
    if (snr > 40) snr = 40;
    return (float)snr;
}

static int decode_slot_locked(int protocol, int sample_rate, const float *samples, int n_samples, float f_min, float f_max,
                    int ldpc_iterations, ftx_decoded_t *out, int max_out) {
    monitor_config_t cfg = {
        .f_min = f_min,
        .f_max = f_max,
        .sample_rate = sample_rate,
        .time_osr = TIME_OSR,
        .freq_osr = FREQ_OSR,
        .protocol = lib_protocol(protocol),
        .symbol_period = protocol == FTX_FT2 ? ftx_symbol_period(FTX_FT2) : 0,
        /* The whole buffer, which may be longer than a slot (the receiver
         * adds audio before it): monitor_init sizes the waterfall from it. */
        .slot_time = (float)n_samples / (float)sample_rate,
    };
    monitor_t mon;
    monitor_init(&mon, &cfg);

    for (int pos = 0; pos + mon.block_size <= n_samples && mon.wf.num_blocks < mon.wf.max_blocks;
         pos += mon.block_size) {
        monitor_process(&mon, samples + pos);
    }

    ftx_candidate_t *candidates = malloc(sizeof(ftx_candidate_t) * MAX_CANDIDATES);
    ftx_message_t *decoded = malloc(sizeof(ftx_message_t) * MAX_DECODED);
    if (!candidates || !decoded) {
        free(candidates);
        free(decoded);
        monitor_free(&mon);
        return 0;
    }
    int num_candidates = ftx_find_candidates(&mon.wf, MAX_CANDIDATES, candidates, MIN_SCORE);
    double noise = noise_power(&mon.wf);
    int num_decoded = 0, count = 0;

    for (int idx = 0; idx < num_candidates && count < max_out; idx++) {
        const ftx_candidate_t *cand = &candidates[idx];
        ftx_message_t message;
        ftx_decode_status_t status;
        if (!ftx_decode_candidate(&mon.wf, cand, ldpc_iterations, &message, &status)) continue;

        bool duplicate = false;
        for (int j = 0; j < num_decoded; j++) {
            if (decoded[j].hash == message.hash &&
                memcmp(decoded[j].payload, message.payload, sizeof(message.payload)) == 0) {
                duplicate = true;
                break;
            }
        }
        if (duplicate || num_decoded >= MAX_DECODED) continue;
        decoded[num_decoded++] = message;

        ftx_decoded_t *d = &out[count];
        ftx_message_offsets_t offsets;
        if (ftx_message_decode(&message, &hash_if, d->text, &offsets) != FTX_MESSAGE_RC_OK) continue;
        d->freq_hz = (mon.min_bin + cand->freq_offset + (float)cand->freq_sub / mon.wf.freq_osr) / mon.symbol_period;
        /* The analysis frame spans two symbols: ft8_lib's time is one
         * symbol late (measured on synthesized slots, all protocols). */
        d->time_sec = (cand->time_offset + (float)cand->time_sub / mon.wf.time_osr - 1) * mon.symbol_period;
        d->snr = message_snr(&mon, cand, &message, protocol, noise);
        count++;
    }

    free(candidates);
    free(decoded);
    monitor_free(&mon);
    return count;
}

/* ---- Encoding ------------------------------------------------------------ */

/* A call that goes in a standard message as it is (not as a hash). */
static bool call_is_standard_locked(const char *call) {
    char text[40], out[FTX_MAX_MESSAGE_LENGTH];
    ftx_message_t msg;
    ftx_message_offsets_t offsets;
    if (!call || !call[0] || strlen(call) > 11 || strchr(call, ' ')) return false;
    snprintf(text, sizeof(text), "CQ %s AA00", call);
    ftx_message_init(&msg);
    if (ftx_message_encode_std(&msg, &hash_if, "CQ", call, "AA00") != FTX_MESSAGE_RC_OK) return false;
    if (ftx_message_decode(&msg, &hash_if, out, &offsets) != FTX_MESSAGE_RC_OK) return false;
    return strcmp(text, out) == 0;
}

static bool is_short_ack(const char *s) {
    return !strcmp(s, "RRR") || !strcmp(s, "RR73") || !strcmp(s, "73");
}

/* As WSJT-X (and the firmware's msg_encode.c) with a non-standard call:
 * "CQ CALL" and "<DX> CALL [RRR|RR73|73]" go as type 4, the call in plain
 * text; anything else as ft8_lib encodes it (a non-standard call in a
 * standard message becomes its hash). ft8_lib alone would send "CQ CALL"
 * with the call hashed, which nobody can read. */
static ftx_message_rc_t encode_text_locked(ftx_message_t *msg, const char *text) {
    char a[16] = "", b[16] = "", c[16] = "", d[4] = "";
    int n = sscanf(text, "%15s %15s %15s %3s", a, b, c, d);
    size_t la = strlen(a);
    ftx_message_init(msg);
    if (n == 2 && !strcmp(a, "CQ") && !call_is_standard_locked(b)) {
        if (ftx_message_encode_nonstd(msg, &hash_if, "CQ", b, "") == FTX_MESSAGE_RC_OK) return FTX_MESSAGE_RC_OK;
        ftx_message_init(msg);
    }
    if ((n == 2 || (n == 3 && is_short_ack(c))) && la > 2 && a[0] == '<' && a[la - 1] == '>') {
        char bare[16];
        snprintf(bare, sizeof(bare), "%.*s", (int)(la - 2), a + 1);
        if (ftx_message_encode_nonstd(msg, &hash_if, bare, b, n == 3 ? c : "") == FTX_MESSAGE_RC_OK)
            return FTX_MESSAGE_RC_OK;
        ftx_message_init(msg);
    }
    return ftx_message_encode(msg, &hash_if, text);
}

static int encode_tones_locked(int protocol, const char *text, uint8_t *tones) {
    ftx_message_t msg;
    if (encode_text_locked(&msg, text) != FTX_MESSAGE_RC_OK) return 0;
    if (protocol == FTX_FT8) {
        ft8_encode(msg.payload, tones);
        return FT8_NN;
    }
    ft4_encode(msg.payload, tones);
    return FT4_NN;
}

/* ---- Locked entry points -------------------------------------------------- */

void ftx_hashtable_age(int max_age) {
    pthread_mutex_lock(&glue_lock);
    hashtable_age_locked(max_age);
    pthread_mutex_unlock(&glue_lock);
}

void ftx_hashtable_remember(const char *callsign) {
    pthread_mutex_lock(&glue_lock);
    hashtable_remember_locked(callsign);
    pthread_mutex_unlock(&glue_lock);
}

int ftx_decode_slot(int protocol, int sample_rate, const float *samples, int n_samples, float f_min, float f_max,
                    int ldpc_iterations, ftx_decoded_t *out, int max_out) {
    pthread_mutex_lock(&glue_lock);
    int n = decode_slot_locked(protocol, sample_rate, samples, n_samples, f_min, f_max, ldpc_iterations, out, max_out);
    pthread_mutex_unlock(&glue_lock);
    return n;
}

int ftx_encode_tones(int protocol, const char *text, uint8_t *tones) {
    pthread_mutex_lock(&glue_lock);
    int n = encode_tones_locked(protocol, text, tones);
    pthread_mutex_unlock(&glue_lock);
    return n;
}

int ftx_call_is_standard(const char *call) {
    pthread_mutex_lock(&glue_lock);
    bool ok = call_is_standard_locked(call);
    pthread_mutex_unlock(&glue_lock);
    return ok;
}
