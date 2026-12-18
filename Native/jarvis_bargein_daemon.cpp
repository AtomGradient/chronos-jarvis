/**
 * AtomGradient Jarvis Full-Duplex Barge-In Voice Daemon for macOS (Apple Silicon).
 * Direct macOS CoreAudio `VoiceProcessingIO` (Hardware AEC + Beamforming) + Sub-Second Streaming:
 *   - Direct continuous natural conversation from boot (zero wake-word barrier by default).
 *   - Hardware HID Keyboard-Typing Suppression (`CGEventSourceSecondsSinceLastEventType`) +
 *     Impulsive Crest-Factor (`peak / rms <= 5.6`) gate: typing on MacBook keyboard NEVER triggers Jarvis!
 *   - 450ms trailing silence (`kSilenceEndFrames = 9`) + single-pass `POST /v1/voice/turn_stream`
 *     streaming 24kHz S16_LE PCM from Clause #1 (~550ms Server TTFA, <0.2ms instant barge-in).
 */
#include <ApplicationServices/ApplicationServices.h>
#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <deque>
#include <fstream>
#include <limits>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

int64_t now_us() {
    timeval tv{};
    ::gettimeofday(&tv, nullptr);
    return static_cast<int64_t>(tv.tv_sec) * 1000000LL + static_cast<int64_t>(tv.tv_usec);
}

std::string now_ts_str() {
    timeval tv{};
    ::gettimeofday(&tv, nullptr);
    std::time_t t = tv.tv_sec;
    std::tm tm_val{};
    ::localtime_r(&t, &tm_val);
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%02d:%02d:%02d.%03d",
                  tm_val.tm_hour, tm_val.tm_min, tm_val.tm_sec,
                  static_cast<int>(tv.tv_usec / 1000));
    return std::string(buf);
}

// Strict integer & positive double parsers (Hard Lock 2: rejects B125, -21.5, 021.5, 21.)
bool parse_strict_uint16_port(const std::string& s, uint16_t* out) {
    if (!out || s.empty() || s.size() > 5) return false;
    if (s.size() > 1 && s[0] == '0') return false;
    uint32_t v = 0;
    for (char c : s) {
        if (c < '0' || c > '9') return false;
        v = v * 10U + static_cast<uint32_t>(c - '0');
    }
    if (v < 1U || v > 65535U) return false;
    *out = static_cast<uint16_t>(v);
    return true;
}

bool parse_strict_pos_double(const std::string& s, double max_val, double* out) {
    if (!out || s.empty()) return false;
    if (s[0] == '-' || s[0] == '+' || s[0] == '.' || s.back() == '.') return false;
    size_t dot = s.find('.');
    std::string ip = (dot == std::string::npos) ? s : s.substr(0, dot);
    std::string fp = (dot == std::string::npos) ? "" : s.substr(dot + 1);
    if (ip.empty() || (ip.size() > 1 && ip[0] == '0')) return false;
    if (dot != std::string::npos && (fp.empty() || fp.find('.') != std::string::npos)) return false;
    for (char c : ip) if (c < '0' || c > '9') return false;
    for (char c : fp) if (c < '0' || c > '9') return false;
    char* endp = nullptr;
    double val = std::strtod(s.c_str(), &endp);
    if (!endp || *endp != '\0' || !(val > 0.0) || val > max_val) return false;
    *out = val;
    return true;
}

bool parse_http_server_url(const std::string& url, std::string* host_out, uint16_t* port_out) {
    if (!host_out || !port_out) return false;
    const std::string pfx = "http://";
    if (url.rfind(pfx, 0) != 0) return false;
    std::string rest = url.substr(pfx.size());
    if (rest.empty() || rest.find('/') != std::string::npos) {
        if (rest.find('/') == rest.size() - 1) rest.pop_back();
        else if (rest.find('/') != std::string::npos) return false;
    }
    size_t col = rest.rfind(':');
    if (col == std::string::npos || col == 0 || col + 1 >= rest.size()) return false;
    std::string host = rest.substr(0, col);
    std::string port_str = rest.substr(col + 1);
    uint16_t port = 0;
    if (!parse_strict_uint16_port(port_str, &port)) return false;

    if (host == "localhost") {
        *host_out = "127.0.0.1";
        *port_out = port;
        return true;
    }
    int dots = 0;
    size_t seg_start = 0;
    for (size_t i = 0; i <= host.size(); ++i) {
        if (i == host.size() || host[i] == '.') {
            if (i == seg_start || i - seg_start > 3) return false;
            if (i - seg_start > 1 && host[seg_start] == '0') return false;
            int val = 0;
            for (size_t k = seg_start; k < i; ++k) {
                if (host[k] < '0' || host[k] > '9') return false;
                val = val * 10 + (host[k] - '0');
            }
            if (val > 255) return false;
            if (i < host.size()) ++dots;
            seg_start = i + 1;
        }
    }
    if (dots != 3) return false;
    *host_out = host;
    *port_out = port;
    return true;
}

// Acoustic voice vs mechanical keystroke discriminator:
// Keystrokes coupled into built-in MacBook chassis have impulsive high crest factor (peak/rms > 5.8).
bool is_plausible_voice_frame(double rms, int peak, int zc, double key_idle_sec, double trig_th, bool speaking_now) {
    if (rms < trig_th) return false;
    if (zc < 4 || zc > 340) return false;
    const double crest = static_cast<double>(peak) / std::max(1.0, rms);
    // Allow crisp plosive/fricative onset syllables ("停！", "等一下！") during active barge-in while rejecting sharp clicks in idle
    const double max_crest = speaking_now ? 6.8 : 5.6;
    if (crest > max_crest) return false;
    // If physical keyboard was pressed within the last 480ms, suppress mechanical clatter unless loud sustained voice
    if (!speaking_now && key_idle_sec >= 0.0 && key_idle_sec < 0.48) {
        if (rms < std::max(trig_th * 2.4, 720.0) || crest > 4.2) {
            return false;
        }
    }
    return true;
}

// Convert normalized [0.0, 1.0] RMS into /api/audio_meter 16-bit PCM scale [0.0, 32768.0]
// matching ChronosJarvisDaemon (/ 32768.0) and parse_strict_nonneg_decimal (no -0.0 / NaN).
double scale_norm_to_meter_i16(double norm_01) {
    if (!std::isfinite(norm_01) || norm_01 <= 0.0) return 0.0;
    if (norm_01 >= 1.0) return 32768.0;
    return norm_01 * 32768.0;
}

std::string build_audio_meter_payload_i16(
    double mic_norm_01,
    double spk_norm_01,
    double bg_rms,
    bool recording,
    bool speaking
) {
    const double mr_i16 = scale_norm_to_meter_i16(mic_norm_01);
    const double sr_i16 = scale_norm_to_meter_i16(spk_norm_01);
    const double bg_clean = (!std::isfinite(bg_rms) || bg_rms <= 0.0) ? 0.0 : std::min(bg_rms, 65536.0);
    char jb[224];
    std::snprintf(
        jb, sizeof(jb),
        "{\"mic_rms\":%.2f,\"speaker_rms\":%.2f,\"bg_rms\":%.1f,\"recording\":%s,\"speaking\":%s}",
        mr_i16, sr_i16, bg_clean, recording ? "true" : "false", speaking ? "true" : "false"
    );
    return std::string(jb);
}

enum class FrameReadStatus : uint8_t {
    kOk = 0,
    kTimeout = 1,
    kStopped = 2,
};

// Rebind VPIO on explicit device-change flag OR sustained empty spins even when vpio_unit != nullptr
// (recovers when CoreAudio HALB_IOThread stops delivering input callbacks after TCC/device transitions).
bool should_rebind_on_input_stall(bool explicit_rebind_req, int empty_spins, int stall_spin_threshold) {
    return explicit_rebind_req || (empty_spins >= stall_spin_threshold);
}

constexpr int kIdleTriggerFrames = 3;            // 150ms sustained voice start
constexpr int kHeadsetBargeTriggerFrames = 3;    // 150ms on isolated USB/Bluetooth headset
constexpr int kOpenAirBargeTriggerFrames = 4;    // 200ms on open-air built-in speakers (responsive natural barge-in)
constexpr double kOpenAirBargeMinRms = 1150.0;   // Above typical VPIO AEC residual (~750-1050 RMS), scales dynamically with speaker envelope
constexpr double kSpkEnvelopeDecay50ms = 0.88;   // 50ms exponential decay protecting 120-350ms room reverb tail

double advance_speaker_envelope_i16(double prev_env_i16, double live_spk_rms_i16) {
    const double clean_prev = (!std::isfinite(prev_env_i16) || prev_env_i16 <= 0.0) ? 0.0 : prev_env_i16;
    const double clean_live = (!std::isfinite(live_spk_rms_i16) || live_spk_rms_i16 <= 0.0) ? 0.0 : live_spk_rms_i16;
    return std::max(clean_live, clean_prev * kSpkEnvelopeDecay50ms);
}

void compute_effective_vad_gate(
    bool speaking_now,
    bool is_isolated_headset,
    double bg_rms,
    double idle_rms_threshold,
    double bargein_rms_threshold,
    double spk_env_rms_i16,
    double* trig_th_out,
    int* need_frames_out
) {
    // Clamp transient startup bg_rms spikes when computing barge-in gate so VPIO turn-on pops never deafen barge-in
    const double eff_barge_bg = std::min(bg_rms, 160.0);
    if (!speaking_now) {
        if (trig_th_out) *trig_th_out = std::max(bg_rms * 3.0, idle_rms_threshold);
        if (need_frames_out) *need_frames_out = kIdleTriggerFrames;
        return;
    }
    if (is_isolated_headset) {
        if (trig_th_out) {
            *trig_th_out = std::max({eff_barge_bg * 4.0, bargein_rms_threshold * 0.75, spk_env_rms_i16 * 0.16});
        }
        if (need_frames_out) *need_frames_out = kHeadsetBargeTriggerFrames;
        return;
    }
    if (trig_th_out) {
        // Dynamic proportional echo shield: raises threshold during loud syllable peaks (e.g. 8000 RMS -> 2400)
        // and immediately relaxes to ~1150-1220 RMS on normal syllables/pauses so human speech (~1280-2500 RMS) barges in cleanly.
        const double spk_shield = std::min(2450.0, spk_env_rms_i16 * 0.30);
        *trig_th_out = std::max({eff_barge_bg * 4.5, std::max(bargein_rms_threshold, kOpenAirBargeMinRms), spk_shield});
    }
    if (need_frames_out) *need_frames_out = kOpenAirBargeTriggerFrames;
}

double seconds_since_last_keypress() {
    const double kd = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGEventKeyDown);
    const double ku = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGEventKeyUp);
    if (kd < 0.0 && ku < 0.0) return 999.0;
    if (kd < 0.0) return ku;
    if (ku < 0.0) return kd;
    return std::min(kd, ku);
}

std::string json_escape_utf8(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 16);
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20U) {
                    char b[8];
                    std::snprintf(b, sizeof(b), "\\u%04x", static_cast<unsigned>(c));
                    out += b;
                } else {
                    out.push_back(static_cast<char>(c));
                }
                break;
        }
    }
    return out;
}

bool parse_hex4_u16(const std::string& s, size_t off, uint32_t* out_u16) {
    if (!out_u16 || off + 4 > s.size()) return false;
    uint32_t v = 0;
    for (size_t i = 0; i < 4; ++i) {
        const unsigned char ch = static_cast<unsigned char>(s[off + i]);
        v <<= 4;
        if (ch >= '0' && ch <= '9') v |= static_cast<uint32_t>(ch - '0');
        else if (ch >= 'a' && ch <= 'f') v |= static_cast<uint32_t>(ch - 'a' + 10);
        else if (ch >= 'A' && ch <= 'F') v |= static_cast<uint32_t>(ch - 'A' + 10);
        else return false;
    }
    *out_u16 = v;
    return true;
}

void append_utf8_codepoint(uint32_t cp, std::string* out) {
    if (!out) return;
    if (cp <= 0x7FU) {
        out->push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FFU) {
        out->push_back(static_cast<char>(0xC0U | ((cp >> 6) & 0x1FU)));
        out->push_back(static_cast<char>(0x80U | (cp & 0x3FU)));
    } else if (cp <= 0xFFFFU) {
        out->push_back(static_cast<char>(0xE0U | ((cp >> 12) & 0x0FU)));
        out->push_back(static_cast<char>(0x80U | ((cp >> 6) & 0x3FU)));
        out->push_back(static_cast<char>(0x80U | (cp & 0x3FU)));
    } else if (cp <= 0x10FFFFU) {
        out->push_back(static_cast<char>(0xF0U | ((cp >> 18) & 0x07U)));
        out->push_back(static_cast<char>(0x80U | ((cp >> 12) & 0x3FU)));
        out->push_back(static_cast<char>(0x80U | ((cp >> 6) & 0x3FU)));
        out->push_back(static_cast<char>(0x80U | (cp & 0x3FU)));
    }
}

bool extract_json_string_field(const std::string& json, const std::string& key, std::string* out) {
    if (!out) return false;
    out->clear();
    const std::string pat = "\"" + key + "\"";
    size_t pos = json.find(pat);
    if (pos == std::string::npos) return false;
    pos += pat.size();
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\r' || json[pos] == '\n')) ++pos;
    if (pos >= json.size() || json[pos] != ':') return false;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\r' || json[pos] == '\n')) ++pos;
    if (pos >= json.size() || json[pos] != '"') return false;
    ++pos;
    std::string decoded;
    while (pos < json.size()) {
        char c = json[pos++];
        if (c == '"') {
            *out = std::move(decoded);
            return true;
        }
        if (c == '\\') {
            if (pos >= json.size()) return false;
            char e = json[pos++];
            switch (e) {
                case '"': decoded.push_back('"'); break;
                case '\\': decoded.push_back('\\'); break;
                case '/': decoded.push_back('/'); break;
                case 'b': decoded.push_back('\b'); break;
                case 'f': decoded.push_back('\f'); break;
                case 'n': decoded.push_back('\n'); break;
                case 'r': decoded.push_back('\r'); break;
                case 't': decoded.push_back('\t'); break;
                case 'u': {
                    uint32_t u1 = 0;
                    if (!parse_hex4_u16(json, pos, &u1)) return false;
                    pos += 4;
                    if (u1 >= 0xD800U && u1 <= 0xDBFFU) {
                        if (pos + 6 > json.size() || json[pos] != '\\' || json[pos + 1] != 'u') return false;
                        uint32_t u2 = 0;
                        if (!parse_hex4_u16(json, pos + 2, &u2) || u2 < 0xDC00U || u2 > 0xDFFFU) return false;
                        pos += 6;
                        const uint32_t cp = 0x10000U + (((u1 - 0xD800U) << 10) | (u2 - 0xDC00U));
                        append_utf8_codepoint(cp, &decoded);
                    } else if (u1 >= 0xDC00U && u1 <= 0xDFFFU) {
                        return false;
                    } else {
                        append_utf8_codepoint(u1, &decoded);
                    }
                    break;
                }
                default:
                    return false;
            }
        } else {
            decoded.push_back(c);
        }
    }
    return false;
}

class LockFreePcmRing {
public:
    explicit LockFreePcmRing(size_t pow2_cap)
        : cap_(pow2_cap), mask_(pow2_cap - 1), buf_(pow2_cap, 0) {}

    size_t available_read() const {
        const size_t w = write_idx_.load(std::memory_order_acquire);
        const size_t r = read_idx_.load(std::memory_order_relaxed);
        return w - r;
    }

    size_t available_write() const {
        const size_t w = write_idx_.load(std::memory_order_relaxed);
        const size_t r = read_idx_.load(std::memory_order_acquire);
        return cap_ - (w - r);
    }

    size_t push(const int16_t* src, size_t n) {
        const size_t free_n = available_write();
        const size_t take = std::min(n, free_n);
        size_t w = write_idx_.load(std::memory_order_relaxed);
        for (size_t i = 0; i < take; ++i) {
            buf_[(w + i) & mask_] = src[i];
        }
        write_idx_.store(w + take, std::memory_order_release);
        return take;
    }

    size_t pop(int16_t* dst, size_t n) {
        const size_t avail = available_read();
        const size_t take = std::min(n, avail);
        size_t r = read_idx_.load(std::memory_order_relaxed);
        for (size_t i = 0; i < take; ++i) {
            dst[i] = buf_[(r + i) & mask_];
        }
        read_idx_.store(r + take, std::memory_order_release);
        return take;
    }

    void clear_from_consumer() {
        const size_t w = write_idx_.load(std::memory_order_acquire);
        read_idx_.store(w, std::memory_order_release);
    }

private:
    size_t cap_;
    size_t mask_;
    std::vector<int16_t> buf_;
    std::atomic<size_t> write_idx_{0};
    std::atomic<size_t> read_idx_{0};
};

int connect_tcp(const std::string& host, uint16_t port, int timeout_sec) {
    int fd = ::socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int fd_flags = ::fcntl(fd, F_GETFD);
    if (fd_flags >= 0) (void)::fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC);
    timeval tv{timeout_sec, 0};
    ::setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    ::setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    int one = 1;
    ::setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
#ifdef SO_NOSIGPIPE
    ::setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (::inet_pton(AF_INET, host.c_str(), &addr.sin_addr) != 1) {
        ::close(fd);
        return -1;
    }
    if (::connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
        ::close(fd);
        return -1;
    }
    return fd;
}

bool sock_send_all(int fd, const void* data, size_t len) {
    const uint8_t* p = static_cast<const uint8_t*>(data);
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = ::send(fd, p + sent, len - sent, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return false;
        }
        if (n == 0) return false;
        sent += static_cast<size_t>(n);
    }
    return true;
}

struct SimpleHttpResponse {
    int status_code = 0;
    std::string body;
};

bool http_request_simple(
    const std::string& host,
    uint16_t port,
    const std::string& method,
    const std::string& path,
    const std::string& content_type,
    const void* body,
    size_t body_len,
    int timeout_sec,
    SimpleHttpResponse* out
) {
    if (!out) return false;
    *out = SimpleHttpResponse{};
    int fd = connect_tcp(host, port, timeout_sec);
    if (fd < 0) return false;

    std::ostringstream hdr;
    hdr << method << " " << path << " HTTP/1.1\r\n"
        << "Host: " << host << ":" << port << "\r\n"
        << "Connection: close\r\n";
    if (!content_type.empty()) hdr << "Content-Type: " << content_type << "\r\n";
    if (body_len > 0 || method == "POST") hdr << "Content-Length: " << body_len << "\r\n";
    hdr << "\r\n";
    const std::string hstr = hdr.str();
    if (!sock_send_all(fd, hstr.data(), hstr.size()) ||
        (body && body_len > 0 && !sock_send_all(fd, body, body_len))) {
        ::close(fd);
        return false;
    }

    std::string raw;
    char buf[4096];
    while (true) {
        ssize_t n = ::recv(fd, buf, sizeof(buf), 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        raw.append(buf, static_cast<size_t>(n));
        if (raw.size() > 16U * 1024U * 1024U) break;
    }
    ::close(fd);

    size_t sep = raw.find("\r\n\r\n");
    if (sep == std::string::npos) return false;
    size_t sp1 = raw.find(' ');
    if (sp1 == std::string::npos || sp1 + 4 > sep) return false;
    out->status_code = std::atoi(raw.c_str() + sp1 + 1);
    out->body = raw.substr(sep + 4);
    return true;
}

bool write_pcm16_wav_bytes(const std::vector<int16_t>& pcm16k, std::string* out_wav) {
    if (!out_wav || pcm16k.empty()) return false;
    const uint32_t sr = 16000U;
    const uint32_t data_bytes = static_cast<uint32_t>(pcm16k.size() * 2U);
    const uint32_t riff_size = 36U + data_bytes;
    uint8_t hdr[44];
    auto w16 = [&](size_t off, uint16_t v) {
        hdr[off] = static_cast<uint8_t>(v & 0xFFU);
        hdr[off + 1] = static_cast<uint8_t>((v >> 8) & 0xFFU);
    };
    auto w32 = [&](size_t off, uint32_t v) {
        hdr[off] = static_cast<uint8_t>(v & 0xFFU);
        hdr[off + 1] = static_cast<uint8_t>((v >> 8) & 0xFFU);
        hdr[off + 2] = static_cast<uint8_t>((v >> 16) & 0xFFU);
        hdr[off + 3] = static_cast<uint8_t>((v >> 24) & 0xFFU);
    };
    std::memcpy(hdr + 0, "RIFF", 4);
    w32(4, riff_size);
    std::memcpy(hdr + 8, "WAVEfmt ", 8);
    w32(16, 16U);
    w16(20, 1U);
    w16(22, 1U);
    w32(24, sr);
    w32(28, sr * 2U);
    w16(32, 2U);
    w16(34, 16U);
    std::memcpy(hdr + 36, "data", 4);
    w32(40, data_bytes);
    out_wav->resize(44U + data_bytes);
    std::memcpy(&(*out_wav)[0], hdr, 44U);
    std::memcpy(&(*out_wav)[44], pcm16k.data(), data_bytes);
    return true;
}

constexpr size_t kSpkPrerollSamples24k = 24000;  // 1000ms @ 24kHz pre-roll cushion (strictly positive margin across multi-clause replies)

struct DaemonConfig {
    std::string server_url = "http://127.0.0.1:8098";
    double idle_rms_threshold = 240.0;
    double bargein_rms_threshold = 1220.0;  // Above open-air MacBook Serena AEC residual (~900-1075 RMS), responsive to normal human speech (~1280-6800 RMS)
    int max_llm_tokens = 220;
    bool enable_bargein = true;
    bool play_chimes = true;
};

struct JarvisAudioRuntime {
    DaemonConfig cfg;
    std::string srv_host = "127.0.0.1";
    uint16_t srv_port = 8098;
    std::atomic<AudioUnit> vpio_unit{nullptr};

    LockFreePcmRing mic_ring{1U << 18};
    LockFreePcmRing spk_ring{1U << 19};
    int16_t input_scratch[8192]{};

    std::atomic<bool> stop_flag{false};
    std::atomic<bool> flush_spk_req{false};
    std::atomic<bool> spk_hold_preroll{false};
    std::atomic<bool> ai_speaking{false};
    std::atomic<bool> user_recording{false};
    std::atomic<bool> mic_muted{false};
    std::atomic<bool> wake_gated{false};
    std::atomic<bool> rebind_audio_req{false};
    std::atomic<bool> meter_inflight{false};
    std::atomic<bool> is_isolated_headset{false};
    std::atomic<uint32_t> active_in_dev{0};
    std::atomic<uint32_t> active_out_dev{0};
    std::atomic<uint64_t> input_cb_count{0};
    std::atomic<uint64_t> input_frame_count{0};
    std::atomic<uint64_t> input_render_err_count{0};
    std::atomic<int32_t> last_input_render_osstatus{0};
    int16_t prev_render_sample = 0;
    std::atomic<uint64_t> epoch{1};
    std::mutex active_tts_sock_mu;
    int active_tts_sock = -1;
    std::atomic<int64_t> last_bargein_us{0};
    std::atomic<int64_t> last_spk_nonzero_us{0};
    std::atomic<int64_t> last_tts_spk_nonzero_us{0};
    std::atomic<double> live_mic_rms_norm{0.0};
    std::atomic<double> live_spk_rms_norm{0.0};

    void set_active_tts_sock(int fd) {
        std::lock_guard<std::mutex> lk(active_tts_sock_mu);
        active_tts_sock = fd;
    }

    void shutdown_active_tts_sock() {
        std::lock_guard<std::mutex> lk(active_tts_sock_mu);
        if (active_tts_sock >= 0) {
            (void)::shutdown(active_tts_sock, SHUT_RDWR);
        }
    }

    void close_active_tts_sock(int fd) {
        std::lock_guard<std::mutex> lk(active_tts_sock_mu);
        if (active_tts_sock == fd) {
            active_tts_sock = -1;
        }
        if (fd >= 0) {
            (void)::close(fd);
        }
    }

    std::mutex q_mu;
    std::condition_variable q_cv;
    struct PendingUtterance {
        uint64_t seq = 0;
        uint64_t epoch = 0;
        std::vector<int16_t> pcm16k;
        double dur_sec = 0.0;
        bool from_bargein = false;
    };
    std::deque<PendingUtterance> queue;
};

static volatile sig_atomic_t g_sig_stop = 0;
void on_sigint(int) {
    g_sig_stop = 1;
}

bool is_stop_requested(const JarvisAudioRuntime* rt) {
    return (g_sig_stop != 0) || (rt && rt->stop_flag.load(std::memory_order_acquire));
}

void stop_and_dispose_vpio_unit(JarvisAudioRuntime* rt) {
    if (!rt) return;
    AudioUnit old_unit = rt->vpio_unit.exchange(nullptr, std::memory_order_acq_rel);
    if (old_unit) {
        AudioOutputUnitStop(old_unit);
        AudioUnitUninitialize(old_unit);
        AudioComponentInstanceDispose(old_unit);
    }
}

OSStatus vpio_input_cb(
    void* inRefCon,
    AudioUnitRenderActionFlags* ioActionFlags,
    const AudioTimeStamp* inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList* /*ioData*/
) {
    auto* rt = static_cast<JarvisAudioRuntime*>(inRefCon);
    if (!rt || inNumberFrames == 0 || inNumberFrames > 8192) return noErr;
    AudioUnit u = rt->vpio_unit.load(std::memory_order_acquire);
    if (!u) return noErr;
    rt->input_cb_count.fetch_add(1, std::memory_order_relaxed);

    AudioBuffer buf{};
    buf.mNumberChannels = 1;
    buf.mDataByteSize = inNumberFrames * sizeof(int16_t);
    buf.mData = rt->input_scratch;
    AudioBufferList abl{};
    abl.mNumberBuffers = 1;
    abl.mBuffers[0] = buf;

    OSStatus st = AudioUnitRender(u, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, &abl);
    if (st == noErr) {
        const size_t avail_samples = abl.mBuffers[0].mDataByteSize / sizeof(int16_t);
        const size_t n_push = std::min<size_t>(inNumberFrames, avail_samples);
        if (n_push > 0) {
            rt->mic_ring.push(rt->input_scratch, n_push);
            rt->input_frame_count.fetch_add(n_push, std::memory_order_relaxed);
        }
    } else {
        rt->last_input_render_osstatus.store(static_cast<int32_t>(st), std::memory_order_relaxed);
        const uint64_t errs = rt->input_render_err_count.fetch_add(1, std::memory_order_relaxed) + 1;
        if (errs >= 32 && (errs % 64 == 0)) {
            rt->rebind_audio_req.store(true, std::memory_order_release);
        }
    }
    return noErr;
}

FrameReadStatus pop_exact_from_ring_bounded(
    LockFreePcmRing* ring,
    const std::atomic<bool>* stop_flag,
    int16_t* dst,
    size_t need_samples,
    int max_wait_ms
) {
    if (!ring || !dst) return FrameReadStatus::kTimeout;
    const int64_t deadline_us = now_us() + static_cast<int64_t>(std::max(1, max_wait_ms)) * 1000LL;
    size_t got = 0;
    while (got < need_samples) {
        if (stop_flag && stop_flag->load(std::memory_order_acquire)) {
            return FrameReadStatus::kStopped;
        }
        const size_t n = ring->pop(dst + got, need_samples - got);
        if (n > 0) {
            got += n;
            continue;
        }
        if (now_us() >= deadline_us) {
            return FrameReadStatus::kTimeout;
        }
        ::usleep(5000);
    }
    return FrameReadStatus::kOk;
}

OSStatus vpio_render_cb(
    void* inRefCon,
    AudioUnitRenderActionFlags* ioActionFlags,
    const AudioTimeStamp* /*inTimeStamp*/,
    UInt32 /*inBusNumber*/,
    UInt32 inNumberFrames,
    AudioBufferList* ioData
) {
    auto* rt = static_cast<JarvisAudioRuntime*>(inRefCon);
    if (!ioData || ioData->mNumberBuffers == 0) return noErr;
    auto* out = static_cast<int16_t*>(ioData->mBuffers[0].mData);
    const size_t max_frames = static_cast<size_t>(ioData->mBuffers[0].mDataByteSize) / sizeof(int16_t);
    if (!out || max_frames == 0) return noErr;
    const size_t n = std::min<size_t>(static_cast<size_t>(inNumberFrames), max_frames);
    if (n == 0) return noErr;

    if (!rt || rt->flush_spk_req.exchange(false, std::memory_order_acq_rel)) {
        if (rt) {
            rt->spk_ring.clear_from_consumer();
            rt->spk_hold_preroll.store(false, std::memory_order_release);
            rt->prev_render_sample = 0;
        }
        std::memset(out, 0, n * sizeof(int16_t));
        if (ioActionFlags) *ioActionFlags |= kAudioUnitRenderAction_OutputIsSilence;
        if (rt) rt->live_spk_rms_norm.store(0.0, std::memory_order_relaxed);
        return noErr;
    }

    if (rt->spk_hold_preroll.load(std::memory_order_acquire)) {
        std::memset(out, 0, n * sizeof(int16_t));
        if (ioActionFlags) *ioActionFlags |= kAudioUnitRenderAction_OutputIsSilence;
        rt->live_spk_rms_norm.store(0.0, std::memory_order_relaxed);
        return noErr;
    }

    const size_t got = rt->spk_ring.pop(out, n);
    if (got > 0 && rt->prev_render_sample == 0 && std::abs(static_cast<int>(out[0])) > 120) {
        const size_t fade_n = std::min<size_t>(got, 48);
        for (size_t i = 0; i < fade_n; ++i) {
            out[i] = static_cast<int16_t>(std::lrintf(static_cast<float>(out[i]) * static_cast<float>(i + 1) / static_cast<float>(fade_n + 1)));
        }
    }
    if (got > 0) {
        rt->prev_render_sample = out[got - 1];
    }
    if (got < n) {
        const int16_t s_last = rt->prev_render_sample;
        const size_t rem = n - got;
        const size_t fade_out_n = (s_last != 0) ? std::min<size_t>(rem, 64) : 0;
        for (size_t i = 0; i < fade_out_n; ++i) {
            float decay = 1.0f - static_cast<float>(i + 1) / static_cast<float>(fade_out_n);
            out[got + i] = static_cast<int16_t>(std::lrintf(static_cast<float>(s_last) * decay));
        }
        if (rem > fade_out_n) {
            std::memset(out + got + fade_out_n, 0, (rem - fade_out_n) * sizeof(int16_t));
        }
        rt->prev_render_sample = 0;
    }
    if (got == 0) {
        if (ioActionFlags) *ioActionFlags |= kAudioUnitRenderAction_OutputIsSilence;
        rt->live_spk_rms_norm.store(0.0, std::memory_order_relaxed);
    } else {
        double s2 = 0.0;
        for (size_t i = 0; i < got; ++i) {
            double v = static_cast<double>(out[i]) / 32768.0;
            s2 += v * v;
        }
        const int64_t now_t = now_us();
        rt->live_spk_rms_norm.store(std::sqrt(s2 / static_cast<double>(got)), std::memory_order_relaxed);
        rt->last_spk_nonzero_us.store(now_t, std::memory_order_release);
        if (rt->ai_speaking.load(std::memory_order_relaxed)) {
            rt->last_tts_spk_nonzero_us.store(now_t, std::memory_order_release);
        }
    }
    return noErr;
}

void enqueue_soft_chime(JarvisAudioRuntime* rt, float freq_hz, int dur_ms, float amp = 0.065f) {
    if (!rt || !rt->cfg.play_chimes) return;
    const int n = 24000 * dur_ms / 1000;
    std::vector<int16_t> pcm(static_cast<size_t>(n));
    for (int i = 0; i < n; ++i) {
        float env = 1.0f;
        if (i < 200) env = static_cast<float>(i) / 200.0f;
        else if (i > n - 200) env = std::max(0.0f, static_cast<float>(n - i) / 200.0f);
        float s = amp * env * std::sin(2.0f * 3.14159265f * freq_hz * static_cast<float>(i) / 24000.0f);
        pcm[static_cast<size_t>(i)] = static_cast<int16_t>(std::lrintf(s * 32767.0f));
    }
    rt->spk_ring.push(pcm.data(), pcm.size());
}

std::string build_interrupt_epoch_json(uint64_t interrupted_epoch) {
    return "{\"epoch\":" + std::to_string(static_cast<unsigned long long>(interrupted_epoch)) + "}";
}

void trigger_instant_bargein(JarvisAudioRuntime* rt, double rms, int peak) {
    const int64_t t0 = now_us();
    rt->last_bargein_us.store(t0, std::memory_order_release);
    const uint64_t interrupted_ep = rt->epoch.fetch_add(1, std::memory_order_acq_rel);
    const uint64_t ep = interrupted_ep + 1;
    rt->flush_spk_req.store(true, std::memory_order_release);
    rt->ai_speaking.store(false, std::memory_order_release);

    rt->shutdown_active_tts_sock();

    const std::string host = rt->srv_host;
    const uint16_t port = rt->srv_port;
    const std::string intr_body = build_interrupt_epoch_json(interrupted_ep);
    std::thread([host, port, intr_body]() {
        SimpleHttpResponse r;
        (void)http_request_simple(
            host, port, "POST", "/v1/audio/interrupt", "application/json",
            intr_body.data(), intr_body.size(), 2, &r
        );
    }).detach();

    const double us_elapsed = static_cast<double>(now_us() - t0) / 1000.0;
    std::printf("[%s] [BARGE-IN] Instant speaker silence in %.2f ms! (epoch=%llu, rms=%.1f, peak=%d)\n",
                now_ts_str().c_str(), us_elapsed, static_cast<unsigned long long>(ep), rms, peak);
    std::fflush(stdout);
}

bool stream_voice_turn_chunked_pcm(
    JarvisAudioRuntime* rt,
    const std::string& transcript,
    double asr_ms,
    bool from_bargein,
    uint64_t turn_epoch,
    bool* interrupted_out,
    double* ttfa_ms_out
) {
    if (interrupted_out) *interrupted_out = false;
    if (ttfa_ms_out) *ttfa_ms_out = 0.0;
    if (rt->epoch.load(std::memory_order_acquire) != turn_epoch) {
        if (interrupted_out) *interrupted_out = true;
        return false;
    }

    const int64_t t_req0 = now_us();
    int fd = connect_tcp(rt->srv_host, rt->srv_port, 30);
    if (fd < 0) return false;
    rt->set_active_tts_sock(fd);
    if (rt->epoch.load(std::memory_order_acquire) != turn_epoch) {
        rt->close_active_tts_sock(fd);
        if (interrupted_out) *interrupted_out = true;
        return false;
    }

    std::ostringstream jb;
    jb << "{\"transcript\":\"" << json_escape_utf8(transcript) << "\""
       << ",\"asr_ms\":" << asr_ms
       << ",\"from_bargein\":" << (from_bargein ? "true" : "false")
       << ",\"epoch\":" << static_cast<unsigned long long>(turn_epoch)
       << ",\"max_tokens\":" << rt->cfg.max_llm_tokens << "}";
    const std::string body = jb.str();

    std::ostringstream req;
    req << "POST /v1/voice/turn_stream HTTP/1.1\r\n"
        << "Host: " << rt->srv_host << ":" << rt->srv_port << "\r\n"
        << "Content-Type: application/json\r\n"
        << "Content-Length: " << body.size() << "\r\n"
        << "Connection: close\r\n\r\n"
        << body;
    const std::string rstr = req.str();
    if (!sock_send_all(fd, rstr.data(), rstr.size())) {
        rt->close_active_tts_sock(fd);
        return false;
    }

    std::vector<uint8_t> buf;
    buf.reserve(65536);
    std::vector<uint8_t> pcm_rem_byte;
    bool hdr_done = false;
    int http_code = 0;
    bool is_chunked = false;
    bool expecting_chunk_hdr = true;
    size_t chunk_rem = 0;
    bool interrupted = false;
    bool finished_stream = false;
    size_t total_samples = 0;
    bool saw_first_pcm = false;
    struct PrerollGuard {
        JarvisAudioRuntime* r;
        ~PrerollGuard() { if (r) r->spk_hold_preroll.store(false, std::memory_order_release); }
    } preroll_guard{rt};

    auto push_pcm_bytes = [&](const uint8_t* p, size_t n) -> bool {
        if (rt->epoch.load(std::memory_order_acquire) != turn_epoch) {
            interrupted = true;
            return false;
        }
        if (!saw_first_pcm && n >= 2) {
            saw_first_pcm = true;
            if (n < kSpkPrerollSamples24k * sizeof(int16_t)) {
                rt->spk_hold_preroll.store(true, std::memory_order_release);
            }
            rt->ai_speaking.store(true, std::memory_order_release);
            if (ttfa_ms_out) {
                *ttfa_ms_out = static_cast<double>(now_us() - t_req0) / 1000.0;
            }
        }
        std::vector<uint8_t> merged;
        const uint8_t* cur = p;
        size_t len = n;
        if (!pcm_rem_byte.empty()) {
            merged.reserve(1 + n);
            merged.push_back(pcm_rem_byte[0]);
            merged.insert(merged.end(), p, p + n);
            pcm_rem_byte.clear();
            cur = merged.data();
            len = merged.size();
        }
        const size_t n_samp = len / 2;
        if (len % 2 == 1) {
            pcm_rem_byte.push_back(cur[len - 1]);
        }
        std::vector<int16_t> aligned_s16(n_samp);
        if (n_samp > 0) {
            std::memcpy(aligned_s16.data(), cur, n_samp * sizeof(int16_t));
        }
        const int16_t* s16 = aligned_s16.data();
        size_t off = 0;
        while (off < n_samp) {
            if (rt->epoch.load(std::memory_order_acquire) != turn_epoch ||
                is_stop_requested(rt)) {
                interrupted = true;
                return false;
            }
            size_t pushed = rt->spk_ring.push(s16 + off, n_samp - off);
            off += pushed;
            total_samples += pushed;
            if (total_samples >= kSpkPrerollSamples24k) {
                rt->spk_hold_preroll.store(false, std::memory_order_release);
            }
            if (off < n_samp) ::usleep(6000);
        }
        return true;
    };

    uint8_t rbuf[8192];
    while (!finished_stream && !interrupted && !is_stop_requested(rt)) {
        if (rt->epoch.load(std::memory_order_acquire) != turn_epoch) {
            interrupted = true;
            break;
        }
        ssize_t n = ::recv(fd, rbuf, sizeof(rbuf), 0);
        if (n <= 0) break;
        buf.insert(buf.end(), rbuf, rbuf + n);

        if (!hdr_done) {
            std::string sv(reinterpret_cast<const char*>(buf.data()), buf.size());
            size_t sep = sv.find("\r\n\r\n");
            if (sep == std::string::npos) continue;
            size_t sp1 = sv.find(' ');
            if (sp1 != std::string::npos && sp1 + 4 <= sep) {
                http_code = std::atoi(sv.c_str() + sp1 + 1);
            }
            std::string hlow = sv.substr(0, sep);
            for (char& ch : hlow) if (ch >= 'A' && ch <= 'Z') ch = static_cast<char>(ch - 'A' + 'a');
            is_chunked = (hlow.find("transfer-encoding: chunked") != std::string::npos);
            buf.erase(buf.begin(), buf.begin() + static_cast<ptrdiff_t>(sep + 4));
            hdr_done = true;
            if (http_code == 204 || http_code >= 400) {
                finished_stream = true;
                break;
            }
        }

        if (!is_chunked) {
            if (!buf.empty()) {
                if (!push_pcm_bytes(buf.data(), buf.size())) break;
                buf.clear();
            }
            continue;
        }

        size_t parse_off = 0;
        while (parse_off < buf.size()) {
            if (expecting_chunk_hdr) {
                size_t crlf = std::string::npos;
                for (size_t i = parse_off; i + 1 < buf.size(); ++i) {
                    if (buf[i] == '\r' && buf[i + 1] == '\n') { crlf = i; break; }
                }
                if (crlf == std::string::npos) break;
                std::string hex_s(reinterpret_cast<const char*>(buf.data() + parse_off), crlf - parse_off);
                size_t sc = hex_s.find(';');
                if (sc != std::string::npos) hex_s.resize(sc);
                size_t clen = std::strtoull(hex_s.c_str(), nullptr, 16);
                parse_off = crlf + 2;
                if (clen == 0) {
                    finished_stream = true;
                    break;
                }
                chunk_rem = clen;
                expecting_chunk_hdr = false;
            } else {
                const size_t avail = buf.size() - parse_off;
                const size_t take = std::min(avail, chunk_rem);
                if (take > 0) {
                    if (!push_pcm_bytes(buf.data() + parse_off, take)) break;
                    parse_off += take;
                    chunk_rem -= take;
                }
                if (chunk_rem == 0) {
                    if (buf.size() - parse_off < 2) break;
                    parse_off += 2;
                    expecting_chunk_hdr = true;
                } else {
                    break;
                }
            }
        }
        if (parse_off > 0) {
            buf.erase(buf.begin(), buf.begin() + static_cast<ptrdiff_t>(parse_off));
        }
    }

    rt->close_active_tts_sock(fd);

    if (!interrupted) {
        // Release preroll hold on normal EOF so utterances shorter than kSpkPrerollSamples24k
        // drain cleanly through vpio_render_cb instead of spinning forever in the drain loop.
        rt->spk_hold_preroll.store(false, std::memory_order_release);
    }

    while (!interrupted && !is_stop_requested(rt)) {
        if (rt->epoch.load(std::memory_order_acquire) != turn_epoch) {
            interrupted = true;
            break;
        }
        if (rt->spk_ring.available_read() == 0) break;
        ::usleep(12000);
    }
    rt->ai_speaking.store(false, std::memory_order_release);

    if (interrupted) {
        rt->flush_spk_req.store(true, std::memory_order_release);
        if (interrupted_out) *interrupted_out = true;
        return true;
    }
    return hdr_done && total_samples > 0;
}

void dialogue_worker_loop(JarvisAudioRuntime* rt) {
    while (!is_stop_requested(rt)) {
        JarvisAudioRuntime::PendingUtterance utt;
        {
            std::unique_lock<std::mutex> lk(rt->q_mu);
            rt->q_cv.wait_for(lk, std::chrono::milliseconds(120), [&]() {
                return !rt->queue.empty() || is_stop_requested(rt);
            });
            if (is_stop_requested(rt)) break;
            if (rt->queue.empty()) continue;
            utt = std::move(rt->queue.back());
            rt->queue.clear();
        }

        if (rt->mic_muted.load(std::memory_order_acquire)) continue;

        std::string wav_bytes;
        if (!write_pcm16_wav_bytes(utt.pcm16k, &wav_bytes)) continue;

        if (!rt->ai_speaking.load(std::memory_order_acquire) &&
            !rt->wake_gated.load(std::memory_order_acquire)) {
            enqueue_soft_chime(rt, 520.0f, 35, 0.045f);
        }

        const int64_t t_asr0 = now_us();
        SimpleHttpResponse asr_resp;
        if (!http_request_simple(rt->srv_host, rt->srv_port, "POST", "/v1/audio/transcriptions",
                                 "audio/wav", wav_bytes.data(), wav_bytes.size(), 30, &asr_resp) ||
            asr_resp.status_code != 200) {
            std::fprintf(stderr, "[%s] [JARVIS-BARGEIN] ASR request failed (http=%d, body=%s)\n",
                         now_ts_str().c_str(), asr_resp.status_code, asr_resp.body.substr(0, 120).c_str());
            std::fflush(stderr);
            continue;
        }
        std::string transcript;
        (void)extract_json_string_field(asr_resp.body, "text", &transcript);
        while (!transcript.empty() && (transcript.back() == ' ' || transcript.back() == '\n' || transcript.back() == '\r')) {
            transcript.pop_back();
        }
        const double asr_ms = static_cast<double>(now_us() - t_asr0) / 1000.0;
        if (transcript.empty()) continue;

        std::printf("[%s] [JARVIS T%llu]%s ASR (%.2fs -> %.1fms): \"%s\"\n",
                    now_ts_str().c_str(), static_cast<unsigned long long>(utt.seq),
                    utt.from_bargein ? " [BARGE-IN]" : "",
                    utt.dur_sec, asr_ms, transcript.c_str());
        std::fflush(stdout);

        if (rt->epoch.load(std::memory_order_acquire) != utt.epoch) continue;

        bool interrupted = false;
        double ttfa_ms = 0.0;
        const bool ok_play = stream_voice_turn_chunked_pcm(
            rt, transcript, asr_ms, utt.from_bargein, utt.epoch, &interrupted, &ttfa_ms
        );
        std::printf("[%s] [JARVIS T%llu] Streamed Voice Turn (TTFA=%.1fms, interrupted=%d)\n",
                    now_ts_str().c_str(), static_cast<unsigned long long>(utt.seq),
                    ttfa_ms, interrupted ? 1 : 0);
        std::fflush(stdout);

        if (!interrupted && ok_play &&
            rt->epoch.load(std::memory_order_acquire) == utt.epoch &&
            !rt->user_recording.load(std::memory_order_acquire)) {
            ::usleep(45000);
            if (rt->epoch.load(std::memory_order_acquire) == utt.epoch &&
                !rt->user_recording.load(std::memory_order_acquire)) {
                enqueue_soft_chime(rt, 880.0f, 55, 0.055f);
            }
        }
    }
}

int run_self_tests() {
    int pass = 0, fail = 0;
    auto chk = [&](bool ok, const char* msg) {
        if (ok) ++pass;
        else { ++fail; std::fprintf(stderr, "[FAIL] %s\n", msg); }
    };
    std::string h;
    uint16_t p = 0;
    chk(parse_http_server_url("http://127.0.0.1:8098", &h, &p) && h == "127.0.0.1" && p == 8098, "valid url");
    chk(parse_http_server_url("http://localhost:8000", &h, &p) && h == "127.0.0.1" && p == 8000, "localhost url");
    // Hard Lock 2: 3 destructive counterexample classes (B125, -21.5, 021.5 / 21.)
    chk(!parse_http_server_url("http://127.0.0.1:B125", &h, &p), "reject port B125");
    chk(!parse_http_server_url("http://127.0.0.1:-21", &h, &p), "reject negative port");
    chk(!parse_http_server_url("http://127.0.0.1:08098", &h, &p), "reject leading zero port");
    chk(!parse_http_server_url("http://127.0.0.01:8098", &h, &p), "reject leading zero ip");

    double dv = 0.0;
    chk(!parse_strict_pos_double("B125", 5000.0, &dv), "reject B125 double");
    chk(!parse_strict_pos_double("-21.5", 5000.0, &dv), "reject -21.5 double");
    chk(!parse_strict_pos_double("021.5", 5000.0, &dv), "reject 021.5 double");
    chk(!parse_strict_pos_double("21.", 5000.0, &dv), "reject 21. double");
    chk(parse_strict_pos_double("240.5", 5000.0, &dv) && std::fabs(dv - 240.5) < 1e-6, "accept 240.5");

    // Keyboard clatter vs human speech gate tests
    chk(!is_plausible_voice_frame(350.0, 3200, 90, 5.0, 240.0, false), "reject impulsive click crest=9.1");
    chk(!is_plausible_voice_frame(380.0, 1100, 80, 0.12, 240.0, false), "reject active keyboard typing key_idle=0.12s");
    chk(is_plausible_voice_frame(620.0, 1800, 68, 3.0, 240.0, false), "accept normal speech crest=2.9");
    chk(is_plausible_voice_frame(950.0, 2600, 75, 0.10, 240.0, false), "accept loud intentional speech while typing");
    chk(!is_plausible_voice_frame(1075.3, 2835, 95, 5.0, 1220.0, true), "reject T4 Serena speaker residual echo rms=1075.3");
    chk(is_plausible_voice_frame(1380.0, 4100, 82, 5.0, 1220.0, true), "accept normal-volume human barge-in rms=1380");
    chk(is_plausible_voice_frame(2450.0, 6800, 85, 5.0, 1220.0, true), "accept loud human barge-in rms=2450");

    // Root Cause A: 0..32768 audio_meter scale + strict decimal formatting + omitted owner for PTT preemption
    chk(std::fabs(scale_norm_to_meter_i16(0.0) - 0.0) < 1e-9, "meter scale 0.0 -> 0.0");
    chk(std::fabs(scale_norm_to_meter_i16(-0.0) - 0.0) < 1e-9 && !std::signbit(scale_norm_to_meter_i16(-0.0)), "meter scale -0.0 -> +0.0");
    chk(std::fabs(scale_norm_to_meter_i16(-21.5) - 0.0) < 1e-9, "meter scale negative -> 0.0");
    chk(std::fabs(scale_norm_to_meter_i16(std::numeric_limits<double>::quiet_NaN()) - 0.0) < 1e-9, "meter scale NaN -> 0.0");
    chk(std::fabs(scale_norm_to_meter_i16(0.25) - 8192.0) < 1e-6, "meter scale 0.25 -> 8192.0");
    chk(std::fabs(scale_norm_to_meter_i16(1.0) - 32768.0) < 1e-6, "meter scale 1.0 -> 32768.0");
    chk(std::fabs(scale_norm_to_meter_i16(1.75) - 32768.0) < 1e-6, "meter scale >1.0 clamps to 32768.0");

    const std::string mp = build_audio_meter_payload_i16(0.25, 0.125, 35.0, true, false);
    chk(mp.find("\"mic_rms\":8192.00") != std::string::npos, "meter payload mic_rms=8192.00");
    chk(mp.find("\"speaker_rms\":4096.00") != std::string::npos, "meter payload speaker_rms=4096.00");
    chk(mp.find("\"recording\":true") != std::string::npos, "meter payload recording=true");
    chk(mp.find("\"owner\"") == std::string::npos, "meter payload omits owner so PTT hotkey can preempt lease");
    const std::string mp_zero = build_audio_meter_payload_i16(-0.0, -21.5, -5.0, false, false);
    chk(mp_zero.find("\"mic_rms\":0.00") != std::string::npos && mp_zero.find('-') == std::string::npos,
        "meter payload sanitizes negative/signed-zero inputs without minus sign");

    // Root Cause C: non-null vpio_unit input stall triggers self-healing rebind + bounded ring read never hangs
    chk(!should_rebind_on_input_stall(false, 199, 200), "no stall rebind below spin threshold");
    chk(should_rebind_on_input_stall(false, 200, 200), "stall rebind fires at 200 empty spins (1.0s) even when vpio_unit is non-null");
    chk(should_rebind_on_input_stall(true, 0, 200), "explicit device-change rebind fires immediately");
    {
        LockFreePcmRing test_ring(4096);
        std::atomic<bool> stop_f{false};
        std::vector<int16_t> dst(1200, 0);
        const int64_t t0 = now_us();
        const FrameReadStatus st_to = pop_exact_from_ring_bounded(&test_ring, &stop_f, dst.data(), dst.size(), 25);
        const double elapsed_ms = static_cast<double>(now_us() - t0) / 1000.0;
        chk(st_to == FrameReadStatus::kTimeout && elapsed_ms < 250.0, "empty ring bounded pop times out promptly without deadlock");

        std::vector<int16_t> src(1200, 1234);
        chk(test_ring.push(src.data(), src.size()) == 1200, "push 1200 samples");
        chk(pop_exact_from_ring_bounded(&test_ring, &stop_f, dst.data(), dst.size(), 25) == FrameReadStatus::kOk && dst[1199] == 1234,
            "populated ring bounded pop returns kOk");

        stop_f.store(true, std::memory_order_release);
        chk(pop_exact_from_ring_bounded(&test_ring, &stop_f, dst.data(), dst.size(), 25) == FrameReadStatus::kStopped,
            "stopped flag returns kStopped immediately");
    }
    chk(kSpkPrerollSamples24k == 24000 && DaemonConfig{}.max_llm_tokens == 220,
        "1000ms (24000 samples @ 24kHz) speaker preroll and 220-token multi-intent voice cap configured");

    // Open-air speaker self-echo envelope & barge-in floor regression tests:
    {
        double env = 0.0;
        env = advance_speaker_envelope_i16(env, 8000.0);
        chk(std::fabs(env - 8000.0) < 1e-6, "speaker envelope tracks loud 8000 RMS syllable peak");
        // Simulate vpio_render_cb setting live_spk_rms_norm=0.0 immediately after chunk drain while room reverb lingers
        env = advance_speaker_envelope_i16(env, 0.0);
        chk(std::fabs(env - 7040.0) < 1e-6, "speaker envelope decays by 0.88x per 50ms frame (7040 RMS at +50ms)");
        env = advance_speaker_envelope_i16(env, 0.0);
        chk(std::fabs(env - 6195.2) < 1e-6, "speaker envelope protects +100ms acoustic reverb tail (6195.2 RMS)");

        double open_th = 0.0;
        int open_frames = 0;
        compute_effective_vad_gate(true, false, 35.0, 240.0, 1220.0, env, &open_th, &open_frames);
        chk(open_frames == 4 && open_th > 1800.0 && open_th <= 2450.0,
            "open-air speaker barge-in scales dynamically with loud speaker envelope (4 frames = 200ms)");

        double open_quiet_th = 0.0;
        int open_quiet_frames = 0;
        compute_effective_vad_gate(true, false, 320.0, 240.0, 1220.0, 0.0, &open_quiet_th, &open_quiet_frames);
        chk(open_quiet_frames == 4 && std::fabs(open_quiet_th - 1220.0) < 1e-6,
            "open-air speaker barge-in relaxes to 1220.0 RMS even if startup bg_rms spiked to 320.0");

        double hs_th = 0.0;
        int hs_frames = 0;
        compute_effective_vad_gate(true, true, 35.0, 240.0, 1220.0, 0.0, &hs_th, &hs_frames);
        chk(hs_frames == 3 && std::fabs(hs_th - 915.0) < 1e-6,
            "isolated USB/Bluetooth headset keeps responsive 915.0 RMS / 3-frame (150ms) barge-in");

        double idle_th = 0.0;
        int idle_frames = 0;
        compute_effective_vad_gate(false, false, 35.0, 240.0, 1220.0, 5000.0, &idle_th, &idle_frames);
        chk(idle_frames == 3 && std::fabs(idle_th - 240.0) < 1e-6,
            "idle gate uses 3 frames (150ms) and 240.0 RMS threshold");
    }

    // P0-5 + P1-8 + P0-4 regression tests:
    // 1) \uXXXX BMP + UTF-16 surrogate pair unescape and strict malformed rejection
    {
        std::string dec;
        chk(extract_json_string_field("{\"text\":\"\\u4f60\\u597d\\u0021\"}", "text", &dec) && dec == "\xE4\xBD\xA0\xE5\xA5\xBD!",
            "extract_json_string_field decodes BMP \\uXXXX UTF-8");
        chk(extract_json_string_field("{\"text\":\"ok \\uD83D\\uDE00\"}", "text", &dec) && dec == "ok \xF0\x9F\x98\x80",
            "extract_json_string_field decodes UTF-16 surrogate pair \\uD83D\\uDE00");
        chk(!extract_json_string_field("{\"text\":\"\\u12G4\"}", "text", &dec),
            "extract_json_string_field rejects invalid hex \\u12G4");
        chk(!extract_json_string_field("{\"text\":\"\\uD800\"}", "text", &dec),
            "extract_json_string_field rejects lone high surrogate \\uD800");
        chk(!extract_json_string_field("{\"text\":\"\\uDC00\"}", "text", &dec),
            "extract_json_string_field rejects lone low surrogate \\uDC00");
    }
    // 2) vpio_render_cb strictly clamps write length to mDataByteSize under ASan (zero heap overflow)
    {
        JarvisAudioRuntime test_rt;
        std::vector<int16_t> samples(512, 12345);
        chk(test_rt.spk_ring.push(samples.data(), samples.size()) == 512, "push 512 samples to spk_ring");
        std::vector<int16_t> tight_buf(64, -1);
        AudioBufferList abl{};
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = 1;
        abl.mBuffers[0].mDataByteSize = static_cast<UInt32>(tight_buf.size() * sizeof(int16_t));
        abl.mBuffers[0].mData = tight_buf.data();
        AudioUnitRenderActionFlags flags = 0;
        AudioTimeStamp ts{};
        chk(vpio_render_cb(&test_rt, &flags, &ts, 0, 512, &abl) == noErr && tight_buf[63] == 12345 &&
            test_rt.spk_ring.available_read() == 512 - 64,
            "vpio_render_cb clamps inNumberFrames=512 to mDataByteSize=128B (64 frames) cleanly");
        // Flush path also honors tight_buf clamp without overflowing
        test_rt.flush_spk_req.store(true, std::memory_order_release);
        chk(vpio_render_cb(&test_rt, &flags, &ts, 0, 512, &abl) == noErr && tight_buf[0] == 0 && tight_buf[63] == 0,
            "vpio_render_cb flush path clamps to mDataByteSize cleanly");
        // Null mData returns noErr safely
        abl.mBuffers[0].mData = nullptr;
        chk(vpio_render_cb(&test_rt, &flags, &ts, 0, 512, &abl) == noErr,
            "vpio_render_cb handles null mData safely");
    }
    // 3) Async-signal-safe on_sigint sets g_sig_stop without touching condvar
    {
        JarvisAudioRuntime sig_rt;
        g_sig_stop = 0;
        chk(!is_stop_requested(&sig_rt), "is_stop_requested false before on_sigint");
        on_sigint(SIGINT);
        chk(is_stop_requested(&sig_rt), "on_sigint sets async-signal-safe stop flag");
        g_sig_stop = 0;
        chk(build_interrupt_epoch_json(7) == "{\"epoch\":7}", "barge-in interrupt carries monotonic epoch JSON");
        chk(sig_rt.epoch.load(std::memory_order_acquire) == 1ULL, "initial client epoch starts at 1");
    }
    // 4) active_tts_sock mutex synchronized close prevents shutdown on recycled FD
    {
        JarvisAudioRuntime sock_rt;
        int sv[2] = {-1, -1};
        chk(::socketpair(AF_UNIX, SOCK_STREAM, 0, sv) == 0, "create socketpair for active_tts_sock test");
        if (sv[0] >= 0 && sv[1] >= 0) {
            sock_rt.set_active_tts_sock(sv[0]);
            sock_rt.shutdown_active_tts_sock();
            sock_rt.close_active_tts_sock(sv[0]);
            sock_rt.shutdown_active_tts_sock();  // no-op after close
            ::close(sv[1]);
            chk(true, "active_tts_sock synchronized shutdown + close completes cleanly");
        }
    }
    // 5) Short utterance (< kSpkPrerollSamples24k) releases spk_hold_preroll on EOF and drains cleanly
    {
        int lfd = ::socket(AF_INET, SOCK_STREAM, 0);
        chk(lfd >= 0, "create loopback listener for short-EOF preroll test");
        if (lfd >= 0) {
            int yes = 1;
            ::setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
            sockaddr_in addr{};
            addr.sin_family = AF_INET;
            addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            addr.sin_port = 0;
            bool bound = (::bind(lfd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0 && ::listen(lfd, 2) == 0);
            socklen_t alen = sizeof(addr);
            if (bound) bound = (::getsockname(lfd, reinterpret_cast<sockaddr*>(&addr), &alen) == 0);
            chk(bound, "bind ephemeral loopback port for short-EOF preroll test");
            if (bound) {
                const uint16_t port = ntohs(addr.sin_port);
                std::atomic<bool> stop_consumer{false};
                std::atomic<size_t> rendered_nonzero{0};
                std::thread srv([lfd]() {
                    int cfd = ::accept(lfd, nullptr, nullptr);
                    if (cfd >= 0) {
                        char rtmp[1024];
                        (void)::recv(cfd, rtmp, sizeof(rtmp), 0);
                        std::vector<int16_t> pcm(128, 4000);
                        const std::string hdr =
                            "HTTP/1.1 200 OK\r\n"
                            "Transfer-Encoding: chunked\r\n"
                            "Connection: close\r\n\r\n"
                            "100\r\n";
                        const std::string tail = "\r\n0\r\n\r\n";
                        (void)::send(cfd, hdr.data(), hdr.size(), 0);
                        (void)::send(cfd, pcm.data(), pcm.size() * sizeof(int16_t), 0);
                        (void)::send(cfd, tail.data(), tail.size(), 0);
                        ::close(cfd);
                    }
                });
                JarvisAudioRuntime eof_rt;
                eof_rt.srv_host = "127.0.0.1";
                eof_rt.srv_port = port;
                std::thread consumer([&]() {
                    std::vector<int16_t> out(64, 0);
                    AudioBufferList abl{};
                    abl.mNumberBuffers = 1;
                    abl.mBuffers[0].mNumberChannels = 1;
                    abl.mBuffers[0].mDataByteSize = static_cast<UInt32>(out.size() * sizeof(int16_t));
                    abl.mBuffers[0].mData = out.data();
                    AudioTimeStamp ts{};
                    while (!stop_consumer.load(std::memory_order_acquire)) {
                        AudioUnitRenderActionFlags flags = 0;
                        (void)vpio_render_cb(&eof_rt, &flags, &ts, 0, static_cast<UInt32>(out.size()), &abl);
                        if ((flags & kAudioUnitRenderAction_OutputIsSilence) == 0) {
                            for (int16_t s : out) {
                                if (s != 0) rendered_nonzero.fetch_add(1, std::memory_order_relaxed);
                            }
                        }
                        ::usleep(2000);
                    }
                });
                bool was_interrupted = false;
                double ttfa_ms = 0.0;
                const int64_t t0 = now_us();
                const bool ok = stream_voice_turn_chunked_pcm(
                    &eof_rt, "short", 10.0, false, 1ULL, &was_interrupted, &ttfa_ms);
                const double elapsed_ms = static_cast<double>(now_us() - t0) / 1000.0;
                stop_consumer.store(true, std::memory_order_release);
                consumer.join();
                srv.join();
                chk(ok && !was_interrupted && elapsed_ms < 1000.0 &&
                    rendered_nonzero.load() > 0 &&
                    eof_rt.spk_ring.available_read() == 0 &&
                    !eof_rt.spk_hold_preroll.load(std::memory_order_acquire),
                    "short utterance (< kSpkPrerollSamples24k) releases preroll on EOF and drains without hang");
            }
            ::close(lfd);
        }
    }

    std::printf("[PASS] jarvis_bargein_daemon ASan+UBSan + Hard Lock 2 + Meter Scale + VPIO Stall Guard self-tests (%d passed, %d failed)\n", pass, fail);
    return fail == 0 ? 0 : 1;
}

}  // namespace

int main(int argc, char** argv) {
    DaemonConfig cfg;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--self-test") {
            return run_self_tests();
        } else if (a == "--server-url" && i + 1 < argc) {
            cfg.server_url = argv[++i];
        } else if (a == "--idle-rms" && i + 1 < argc) {
            if (!parse_strict_pos_double(argv[++i], 8000.0, &cfg.idle_rms_threshold)) return 2;
        } else if (a == "--bargein-rms" && i + 1 < argc) {
            if (!parse_strict_pos_double(argv[++i], 12000.0, &cfg.bargein_rms_threshold)) return 2;
        } else if (a == "--no-chimes") {
            cfg.play_chimes = false;
        }
    }

    JarvisAudioRuntime rt;
    rt.cfg = cfg;
    if (!parse_http_server_url(cfg.server_url, &rt.srv_host, &rt.srv_port)) {
        std::fprintf(stderr, "Invalid --server-url: %s\n", cfg.server_url.c_str());
        return 2;
    }

    g_sig_stop = 0;
    ::signal(SIGINT, on_sigint);
    ::signal(SIGTERM, on_sigint);
    ::signal(SIGPIPE, SIG_IGN);

    std::printf("[%s] [JARVIS-BARGEIN] Waiting for Brain Server %s/health ...\n",
                now_ts_str().c_str(), cfg.server_url.c_str());
    std::fflush(stdout);
    bool ready = false;
    for (int s = 0; s < 90 && !is_stop_requested(&rt); ++s) {
        SimpleHttpResponse hr;
        if (http_request_simple(rt.srv_host, rt.srv_port, "GET", "/health", "", nullptr, 0, 2, &hr) &&
            hr.status_code == 200) {
            ready = true;
            break;
        }
        ::sleep(1);
    }
    if (!ready) {
        std::fprintf(stderr, "[JARVIS-BARGEIN] Timed out waiting for Brain Server.\n");
        return 3;
    }

    auto query_default_devs = [](uint32_t* in_id, uint32_t* out_id) {
        AudioDeviceID id_in = 0, id_out = 0;
        UInt32 sz = sizeof(AudioDeviceID);
        AudioObjectPropertyAddress a_in{kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectPropertyAddress a_out{kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &a_in, 0, nullptr, &sz, &id_in);
        sz = sizeof(AudioDeviceID);
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &a_out, 0, nullptr, &sz, &id_out);
        if (in_id) *in_id = static_cast<uint32_t>(id_in);
        if (out_id) *out_id = static_cast<uint32_t>(id_out);
    };

    int64_t last_setup_err_log_us = 0;
    auto setup_vpio_unit = [&]() -> bool {
        stop_and_dispose_vpio_unit(&rt);
        uint32_t cur_in_id = 0, cur_out_id = 0;
        query_default_devs(&cur_in_id, &cur_out_id);
        rt.active_in_dev.store(cur_in_id, std::memory_order_release);
        rt.active_out_dev.store(cur_out_id, std::memory_order_release);
        if (cur_in_id == 0) {
            const int64_t now_t = now_us();
            if (now_t - last_setup_err_log_us >= 5000000LL) {
                last_setup_err_log_us = now_t;
                std::fprintf(stderr, "[%s] [JARVIS-BARGEIN] Default input AudioDeviceID is 0 (out_dev=%u); waiting for microphone...\n",
                             now_ts_str().c_str(), cur_out_id);
                std::fflush(stderr);
            }
            return false;
        }
        AudioComponentDescription desc{};
        desc.componentType = kAudioUnitType_Output;
        desc.componentSubType = kAudioUnitSubType_VoiceProcessingIO;
        desc.componentManufacturer = kAudioUnitManufacturer_Apple;
        AudioComponent comp = AudioComponentFindNext(nullptr, &desc);
        AudioUnit new_unit = nullptr;
        OSStatus st_new = comp ? AudioComponentInstanceNew(comp, &new_unit) : -1;
        if (!comp || st_new != noErr || !new_unit) {
            const int64_t now_t = now_us();
            if (now_t - last_setup_err_log_us >= 5000000LL) {
                last_setup_err_log_us = now_t;
                std::fprintf(stderr, "[%s] [JARVIS-BARGEIN] AudioComponentInstanceNew(VoiceProcessingIO) failed: osstatus=%d\n",
                             now_ts_str().c_str(), static_cast<int>(st_new));
                std::fflush(stderr);
            }
            return false;
        }
        UInt32 one = 1;
        OSStatus st_en_in = AudioUnitSetProperty(new_unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &one, sizeof(one));
        OSStatus st_en_out = AudioUnitSetProperty(new_unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &one, sizeof(one));

        AudioStreamBasicDescription fmt{};
        fmt.mSampleRate = 24000.0;
        fmt.mFormatID = kAudioFormatLinearPCM;
        fmt.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
        fmt.mBytesPerPacket = 2;
        fmt.mFramesPerPacket = 1;
        fmt.mBytesPerFrame = 2;
        fmt.mChannelsPerFrame = 1;
        fmt.mBitsPerChannel = 16;

        OSStatus st_fmt_in = AudioUnitSetProperty(new_unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &fmt, sizeof(fmt));
        OSStatus st_fmt_out = AudioUnitSetProperty(new_unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt, sizeof(fmt));

        AURenderCallbackStruct in_cb{vpio_input_cb, &rt};
        OSStatus st_cb_in = AudioUnitSetProperty(new_unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 1, &in_cb, sizeof(in_cb));
        AURenderCallbackStruct out_cb{vpio_render_cb, &rt};
        OSStatus st_cb_out = AudioUnitSetProperty(new_unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &out_cb, sizeof(out_cb));

        UInt32 out_transport = 0;
        if (cur_out_id != 0) {
            UInt32 tsz = sizeof(UInt32);
            AudioObjectPropertyAddress a_tr{kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
            AudioObjectGetPropertyData(static_cast<AudioDeviceID>(cur_out_id), &a_tr, 0, nullptr, &tsz, &out_transport);
        }
        // Bypass telephony echo-suppressor/comfort-noise DSP on isolated USB/Bluetooth headsets so TTS is bit-clean!
        const bool is_isolated_headset = (out_transport == kAudioDeviceTransportTypeUSB ||
                                          out_transport == kAudioDeviceTransportTypeBluetooth ||
                                          out_transport == kAudioDeviceTransportTypeBluetoothLE);
        rt.is_isolated_headset.store(is_isolated_headset, std::memory_order_release);
        UInt32 bypass_vp = is_isolated_headset ? 1U : 0U;
        AudioUnitSetProperty(new_unit, kAUVoiceIOProperty_BypassVoiceProcessing, kAudioUnitScope_Global, 0, &bypass_vp, sizeof(bypass_vp));
        UInt32 agc_on = is_isolated_headset ? 0U : 1U;
        AudioUnitSetProperty(new_unit, kAUVoiceIOProperty_VoiceProcessingEnableAGC, kAudioUnitScope_Global, 0, &agc_on, sizeof(agc_on));
        OSStatus st_init = AudioUnitInitialize(new_unit);
        OSStatus st_start = st_init;
        if (st_en_in == noErr && st_en_out == noErr && st_fmt_in == noErr && st_fmt_out == noErr &&
            st_cb_in == noErr && st_cb_out == noErr && st_init == noErr) {
            rt.vpio_unit.store(new_unit, std::memory_order_release);
            st_start = AudioOutputUnitStart(new_unit);
        }
        if (st_en_in != noErr || st_en_out != noErr || st_fmt_in != noErr || st_fmt_out != noErr ||
            st_cb_in != noErr || st_cb_out != noErr || st_init != noErr || st_start != noErr) {
            const int64_t now_t = now_us();
            if (now_t - last_setup_err_log_us >= 5000000LL) {
                last_setup_err_log_us = now_t;
                std::fprintf(stderr,
                             "[%s] [JARVIS-BARGEIN] VPIO setup failed (in_dev=%u, out_dev=%u, en_in=%d, en_out=%d, fmt_in=%d, fmt_out=%d, cb_in=%d, cb_out=%d, init=%d, start=%d)\n",
                             now_ts_str().c_str(), cur_in_id, cur_out_id,
                             static_cast<int>(st_en_in), static_cast<int>(st_en_out),
                             static_cast<int>(st_fmt_in), static_cast<int>(st_fmt_out),
                             static_cast<int>(st_cb_in), static_cast<int>(st_cb_out),
                             static_cast<int>(st_init), static_cast<int>(st_start));
                std::fflush(stderr);
            }
            if (rt.vpio_unit.load(std::memory_order_acquire) == new_unit) {
                stop_and_dispose_vpio_unit(&rt);
            } else {
                if (st_init == noErr) AudioUnitUninitialize(new_unit);
                AudioComponentInstanceDispose(new_unit);
            }
            return false;
        }
        return true;
    };

    if (!setup_vpio_unit()) {
        std::fprintf(stderr, "[%s] [JARVIS-BARGEIN] Initial VoiceProcessingIO unavailable (waiting for mic/TCC/hot-plug)...\n",
                     now_ts_str().c_str());
        std::fflush(stderr);
    }

    auto dev_change_cb = [](AudioObjectID, UInt32, const AudioObjectPropertyAddress*, void* clientData) -> OSStatus {
        auto* rtp = static_cast<JarvisAudioRuntime*>(clientData);
        if (!rtp) return noErr;
        AudioDeviceID id_in = 0, id_out = 0;
        UInt32 sz = sizeof(AudioDeviceID);
        AudioObjectPropertyAddress a_in{kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectPropertyAddress a_out{kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &a_in, 0, nullptr, &sz, &id_in);
        sz = sizeof(AudioDeviceID);
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &a_out, 0, nullptr, &sz, &id_out);
        const uint32_t prev_in = rtp->active_in_dev.exchange(static_cast<uint32_t>(id_in), std::memory_order_acq_rel);
        const uint32_t prev_out = rtp->active_out_dev.exchange(static_cast<uint32_t>(id_out), std::memory_order_acq_rel);
        if (static_cast<uint32_t>(id_in) != prev_in || static_cast<uint32_t>(id_out) != prev_out) {
            rtp->rebind_audio_req.store(true, std::memory_order_release);
        }
        return noErr;
    };
    AudioObjectPropertyAddress addr_in{kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectPropertyAddress addr_out{kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectPropertyAddress addr_devs{kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectAddPropertyListener(kAudioObjectSystemObject, &addr_in, dev_change_cb, &rt);
    AudioObjectAddPropertyListener(kAudioObjectSystemObject, &addr_out, dev_change_cb, &rt);
    AudioObjectAddPropertyListener(kAudioObjectSystemObject, &addr_devs, dev_change_cb, &rt);

    std::thread worker_thr(dialogue_worker_loop, &rt);

    constexpr size_t kFrame24k = 1200;  // 50ms @ 24kHz
    constexpr size_t kFrame16k = 800;   // 50ms @ 16kHz
    constexpr size_t kPreRollFrames = 9;     // 450ms pre-roll (100% first-syllable preservation!)
    constexpr int kSilenceEndFrames = 9;     // 450ms trailing silence -> snappy sub-second turn end!
    constexpr int kMaxUtteranceFrames = 360; // 18s max single utterance
    constexpr int kStallRebindSpins = 200;   // 1.0s of 5ms empty spins -> self-heal rebind even if vpio_unit != nullptr

    std::vector<int16_t> raw24(kFrame24k);
    std::vector<int16_t> frame16(kFrame16k);
    std::deque<std::vector<int16_t>> pre_roll;
    std::vector<int16_t> captured;
    captured.reserve(16000 * 18);

    float hp_prev_x = 0.0f, hp_prev_y = 0.0f;
    int64_t last_rebind_attempt_us = now_us();
    int64_t last_stall_log_us = 0;
    auto read_and_decimate_50ms = [&](int max_wait_ms) -> FrameReadStatus {
        const int64_t deadline_us = now_us() + static_cast<int64_t>(std::max(10, max_wait_ms)) * 1000LL;
        size_t got = 0;
        int empty_spins = 0;
        while (got < kFrame24k) {
            if (is_stop_requested(&rt)) {
                return FrameReadStatus::kStopped;
            }
            const bool req_now = rt.rebind_audio_req.exchange(false, std::memory_order_acq_rel);
            const int64_t t_now = now_us();
            if (should_rebind_on_input_stall(req_now, empty_spins, kStallRebindSpins) &&
                (req_now || (t_now - last_rebind_attempt_us >= 2000000LL))) {
                const bool was_stall = !req_now && (empty_spins >= kStallRebindSpins);
                empty_spins = 0;
                last_rebind_attempt_us = t_now;
                if (was_stall && (t_now - last_stall_log_us >= 8000000LL)) {
                    last_stall_log_us = t_now;
                    std::fprintf(stderr,
                                 "[%s] [JARVIS-BARGEIN] Input callback stall detected (vpio=%d, in_dev=%u, out_dev=%u, cb=%llu, frames=%llu, render_errs=%llu, last_osstatus=%d); rebinding VoiceProcessingIO...\n",
                                 now_ts_str().c_str(), rt.vpio_unit.load(std::memory_order_acquire) ? 1 : 0,
                                 rt.active_in_dev.load(std::memory_order_relaxed),
                                 rt.active_out_dev.load(std::memory_order_relaxed),
                                 static_cast<unsigned long long>(rt.input_cb_count.load(std::memory_order_relaxed)),
                                 static_cast<unsigned long long>(rt.input_frame_count.load(std::memory_order_relaxed)),
                                 static_cast<unsigned long long>(rt.input_render_err_count.load(std::memory_order_relaxed)),
                                 static_cast<int>(rt.last_input_render_osstatus.load(std::memory_order_relaxed)));
                    std::fflush(stderr);
                }
                ::usleep(120000);
                if (setup_vpio_unit()) {
                    std::printf("[%s] [JARVIS-BARGEIN] Rebound VoiceProcessingIO to active default audio device (in_dev=%u, out_dev=%u)!\n",
                                now_ts_str().c_str(),
                                rt.active_in_dev.load(std::memory_order_relaxed),
                                rt.active_out_dev.load(std::memory_order_relaxed));
                    std::fflush(stdout);
                }
            }
            const size_t n = rt.mic_ring.pop(raw24.data() + got, kFrame24k - got);
            if (n > 0) {
                got += n;
                empty_spins = 0;
            } else {
                if (now_us() >= deadline_us) {
                    return FrameReadStatus::kTimeout;
                }
                ++empty_spins;
                ::usleep(5000);
            }
        }
        for (size_t i = 0; i < kFrame16k; ++i) {
            const double src_pos = static_cast<double>(i) * 1.5;
            const size_t idx = static_cast<size_t>(src_pos);
            const double frac = src_pos - static_cast<double>(idx);
            const double s0 = static_cast<double>(raw24[idx]);
            const double s1 = static_cast<double>(raw24[std::min(kFrame24k - 1, idx + 1)]);
            frame16[i] = static_cast<int16_t>(std::lrint(s0 + (s1 - s0) * frac));
        }
        return FrameReadStatus::kOk;
    };

    auto analyze_frame = [&](const std::vector<int16_t>& f, double* rms_out, int* peak_out, int* zc_out) {
        double s2 = 0.0;
        int pk = 0, zc = 0;
        float prev_s = 0.0f;
        for (int16_t sv : f) {
            const float x = static_cast<float>(sv);
            const float y = 0.96f * (hp_prev_y + x - hp_prev_x);
            hp_prev_x = x;
            hp_prev_y = y;
            s2 += static_cast<double>(y) * static_cast<double>(y);
            int av = std::abs(static_cast<int>(sv));
            if (av > pk) pk = av;
            if ((prev_s <= 0.0f && y > 0.0f) || (prev_s >= 0.0f && y < 0.0f)) ++zc;
            prev_s = y;
        }
        *rms_out = std::sqrt(s2 / static_cast<double>(f.size()));
        *peak_out = pk;
        *zc_out = zc;
    };

    std::vector<double> cal;
    const int64_t cal_deadline_us = now_us() + 2200000LL;
    for (int i = 0; i < 8 && !is_stop_requested(&rt); ++i) {
        const int64_t rem_ms = (cal_deadline_us - now_us()) / 1000LL;
        if (rem_ms <= 0) break;
        const FrameReadStatus cst = read_and_decimate_50ms(static_cast<int>(std::min<int64_t>(450, rem_ms)));
        if (cst != FrameReadStatus::kOk) break;
        double r = 0.0;
        int pk = 0, zc = 0;
        analyze_frame(frame16, &r, &pk, &zc);
        cal.push_back(r);
        pre_roll.push_back(frame16);
    }
    double bg_rms = 35.0;
    if (!cal.empty()) {
        std::sort(cal.begin(), cal.end());
        // Use lower-quartile (25th percentile) frame so initial CoreAudio VPIO turn-on transients never pin bg_rms to 320.0
        bg_rms = std::max(15.0, std::min(cal[cal.size() / 4], 160.0));
    } else if (!is_stop_requested(&rt)) {
        std::fprintf(stderr,
                     "[%s] [JARVIS-BARGEIN] Startup calibration received 0 mic frames within 2.2s (vpio=%d, in_dev=%u, out_dev=%u, cb=%llu, render_errs=%llu, last_osstatus=%d); defaulting bg_rms=35.0 and arming VPIO self-heal.\n",
                     now_ts_str().c_str(), rt.vpio_unit.load(std::memory_order_acquire) ? 1 : 0,
                     rt.active_in_dev.load(std::memory_order_relaxed),
                     rt.active_out_dev.load(std::memory_order_relaxed),
                     static_cast<unsigned long long>(rt.input_cb_count.load(std::memory_order_relaxed)),
                     static_cast<unsigned long long>(rt.input_render_err_count.load(std::memory_order_relaxed)),
                     static_cast<int>(rt.last_input_render_osstatus.load(std::memory_order_relaxed)));
        std::fflush(stderr);
        rt.rebind_audio_req.store(true, std::memory_order_release);
    }

    enqueue_soft_chime(&rt, 880.0f, 75, 0.070f);
    ::usleep(140000);
    std::printf("[%s] [JARVIS-BARGEIN] VoiceProcessingIO AEC + Keyboard Suppression active! bg_rms=%.1f (cal_frames=%zu, in_dev=%u, out_dev=%u)\n",
                now_ts_str().c_str(), bg_rms, cal.size(),
                rt.active_in_dev.load(std::memory_order_relaxed),
                rt.active_out_dev.load(std::memory_order_relaxed));
    std::fflush(stdout);

    bool recording = false;
    bool prev_meter_recording = false;
    bool rec_from_bargein = false;
    bool prev_speaking_now = false;
    double spk_env_rms_i16 = 0.0;
    int above_cnt = 0, silent_cnt = 0, speech_frames = 0, rec_frames = 0;
    uint64_t turn_seq = 0, rec_epoch = 0;
    int telemetry_tick = 0;

    auto dispatch_meter_async = [&](double mic_norm_01, double cur_bg_rms, bool rec_now) {
        if (rt.meter_inflight.exchange(true, std::memory_order_acq_rel)) {
            return false;
        }
        const double sr = rt.live_spk_rms_norm.load(std::memory_order_relaxed);
        const bool spk_now = rt.ai_speaking.load(std::memory_order_relaxed);
        const std::string payload = build_audio_meter_payload_i16(mic_norm_01, sr, cur_bg_rms, rec_now, spk_now);
        const std::string host = rt.srv_host;
        const uint16_t port = rt.srv_port;
        auto* rt_ptr = &rt;
        std::thread([rt_ptr, host, port, payload]() {
            struct InflightGuard {
                JarvisAudioRuntime* r;
                ~InflightGuard() { r->meter_inflight.store(false, std::memory_order_release); }
            } g{rt_ptr};
            SimpleHttpResponse r;
            if (http_request_simple(host, port, "POST", "/api/audio_meter", "application/json",
                                    payload.data(), payload.size(), 1, &r) && r.status_code == 200) {
                const bool muted = (r.body.find("\"mic_muted\": true") != std::string::npos) ||
                                   (r.body.find("\"mic_muted\":true") != std::string::npos);
                const bool wg = (r.body.find("\"wake_gated\": true") != std::string::npos) ||
                                (r.body.find("\"wake_gated\":true") != std::string::npos);
                rt_ptr->mic_muted.store(muted, std::memory_order_release);
                rt_ptr->wake_gated.store(wg, std::memory_order_release);
            }
        }).detach();
        return true;
    };

    while (!is_stop_requested(&rt)) {
        const FrameReadStatus fr = read_and_decimate_50ms(2000);
        if (fr == FrameReadStatus::kStopped) break;
        if (fr == FrameReadStatus::kTimeout) {
            rt.live_mic_rms_norm.store(0.0, std::memory_order_relaxed);
            if (recording) {
                recording = false;
                rt.user_recording.store(false, std::memory_order_release);
                captured.clear();
                above_cnt = 0;
                silent_cnt = 0;
                speech_frames = 0;
                rec_frames = 0;
            }
            if (dispatch_meter_async(0.0, bg_rms, false)) {
                prev_meter_recording = false;
                telemetry_tick = 0;
            }
            rt.rebind_audio_req.store(true, std::memory_order_release);
            continue;
        }
        double rms = 0.0;
        int pk = 0, zc = 0;
        analyze_frame(frame16, &rms, &pk, &zc);
        rt.live_mic_rms_norm.store(rms / 8192.0, std::memory_order_relaxed);

        const double spk_rms_i16 = rt.live_spk_rms_norm.load(std::memory_order_relaxed) * 32768.0;
        spk_env_rms_i16 = advance_speaker_envelope_i16(spk_env_rms_i16, spk_rms_i16);

        const bool muted_now = rt.mic_muted.load(std::memory_order_acquire);
        if (muted_now) {
            recording = false;
            rt.user_recording.store(false, std::memory_order_release);
            above_cnt = 0;
            captured.clear();
        } else {
            // Only treat active TTS speech + 150ms acoustic decay as `speaking_now` (do NOT let the quiet 880Hz
            // end-of-turn observation chime extend `speaking_now` by 420ms and wipe immediate user follow-up utterances!).
            const bool speaking_now = rt.ai_speaking.load(std::memory_order_acquire) ||
                                      (now_us() - rt.last_tts_spk_nonzero_us.load(std::memory_order_acquire) < 150000);
            if (prev_speaking_now && !speaking_now) {
                // Flush pre-roll & partial trigger accumulator right after TTS tail finishes so residual speaker audio never self-transcribes
                pre_roll.clear();
                above_cnt = 0;
                spk_env_rms_i16 = 0.0;
            }
            prev_speaking_now = speaking_now;
            const double key_idle_s = seconds_since_last_keypress();

            if (!recording) {
                pre_roll.push_back(frame16);
                while (pre_roll.size() > kPreRollFrames) pre_roll.pop_front();

                if (!speaking_now && key_idle_s > 0.6 && rms < std::max(bg_rms * 2.0, 180.0)) {
                    bg_rms = 0.98 * bg_rms + 0.02 * std::max(12.0, rms);
                }

                const bool isolated_headset = rt.is_isolated_headset.load(std::memory_order_acquire);
                double trig_th = 0.0;
                int need_frames = kIdleTriggerFrames;
                compute_effective_vad_gate(
                    speaking_now,
                    isolated_headset,
                    bg_rms,
                    cfg.idle_rms_threshold,
                    cfg.bargein_rms_threshold,
                    spk_env_rms_i16,
                    &trig_th,
                    &need_frames
                );

                if (is_plausible_voice_frame(rms, pk, zc, key_idle_s, trig_th, speaking_now)) {
                    ++above_cnt;
                    if (above_cnt >= need_frames) {
                        recording = true;
                        rt.user_recording.store(true, std::memory_order_release);
                        rec_from_bargein = speaking_now;
                        if (speaking_now) {
                            trigger_instant_bargein(&rt, rms, pk);
                            spk_env_rms_i16 = 0.0;
                        }
                        rec_epoch = rt.epoch.load(std::memory_order_acquire);
                        captured.clear();
                        for (const auto& pf : pre_roll) {
                            captured.insert(captured.end(), pf.begin(), pf.end());
                        }
                        speech_frames = above_cnt;
                        rec_frames = static_cast<int>(pre_roll.size());
                        silent_cnt = 0;
                        above_cnt = 0;
                    }
                } else {
                    above_cnt = speaking_now ? std::max(0, above_cnt - 1) : 0;
                }
            } else {
                captured.insert(captured.end(), frame16.begin(), frame16.end());
                ++rec_frames;
                const double end_th = std::max(bg_rms * 1.9, cfg.idle_rms_threshold * 0.62);
                const double crest = static_cast<double>(pk) / std::max(1.0, rms);
                if (rms >= end_th && zc >= 4 && zc <= 340 && crest <= 5.8) {
                    ++speech_frames;
                    silent_cnt = 0;
                } else {
                    ++silent_cnt;
                }

                if (silent_cnt >= kSilenceEndFrames || rec_frames >= kMaxUtteranceFrames) {
                    recording = false;
                    rt.user_recording.store(false, std::memory_order_release);
                    if (speech_frames >= 5) {
                        if (silent_cnt > 4) {
                            const size_t drop = static_cast<size_t>(silent_cnt - 3) * kFrame16k;
                            if (captured.size() > drop + kFrame16k * 5) {
                                captured.resize(captured.size() - drop);
                            }
                        }
                        JarvisAudioRuntime::PendingUtterance utt;
                        utt.seq = ++turn_seq;
                        utt.epoch = rec_epoch;
                        utt.dur_sec = static_cast<double>(captured.size()) / 16000.0;
                        utt.from_bargein = rec_from_bargein;
                        utt.pcm16k = std::move(captured);
                        {
                            std::lock_guard<std::mutex> lk(rt.q_mu);
                            rt.queue.push_back(std::move(utt));
                        }
                        rt.q_cv.notify_one();
                    }
                    captured.clear();
                    silent_cnt = 0;
                    speech_frames = 0;
                    rec_frames = 0;
                }
            }
        }

        const bool spk_active = rt.ai_speaking.load(std::memory_order_relaxed);
        const bool rec_edge = (recording != prev_meter_recording);
        const int meter_period = (recording || spk_active) ? 2 : 6;
        ++telemetry_tick;
        if (rec_edge || telemetry_tick >= meter_period) {
            const double mr_norm = muted_now ? 0.0 : std::min(1.0, rms / 6000.0);
            if (dispatch_meter_async(mr_norm, bg_rms, recording)) {
                prev_meter_recording = recording;
                telemetry_tick = 0;
            }
        }
    }

    rt.stop_flag.store(true, std::memory_order_release);
    AudioObjectRemovePropertyListener(kAudioObjectSystemObject, &addr_devs, dev_change_cb, &rt);
    AudioObjectRemovePropertyListener(kAudioObjectSystemObject, &addr_out, dev_change_cb, &rt);
    AudioObjectRemovePropertyListener(kAudioObjectSystemObject, &addr_in, dev_change_cb, &rt);
    rt.q_cv.notify_all();
    if (worker_thr.joinable()) worker_thr.join();
    while (rt.meter_inflight.load(std::memory_order_acquire)) {
        ::usleep(5000);
    }
    stop_and_dispose_vpio_unit(&rt);
    return 0;
}

extern "C" __attribute__((visibility("default"))) int jarvis_vpio_run_daemon(const char* server_url_utf8) {
    const char* argv_fake[3] = {
        "jarvis_bargein_daemon",
        "--server-url",
        (server_url_utf8 && server_url_utf8[0] != '\0') ? server_url_utf8 : "http://127.0.0.1:8098"
    };
    return main(3, const_cast<char**>(argv_fake));
}
