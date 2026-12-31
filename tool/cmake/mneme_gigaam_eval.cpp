// Fast native GigaAM-v4 encoder-cache CLI for large-scale boosting calibration.
//
// Subcommands:
//   encode --model <gguf> --manifest <jsonl> --cache-dir <dir>
//          [--threads 4] [--stream-context-ms 320] [--chunk-ms 100]
//     Loads the GGUF model once, reads each WAV in manifest.jsonl, runs BOTH
//     the production offline encoder and the production streaming chunked
//     encoder (skipping redundant beam decoding), writes compact .enc files,
//     and prints summary JSONL lines with encode timings.
//
//   eval --model <gguf> --jobs <jsonl> --cache-dir <dir> --configs <jsonl>
//        --out <jsonl> [--threads 4]
//     Loads tokenizer + HostDecoderWeights once, caches each unique .enc file
//     in memory (optional bounded footprint), and evaluates every config x job
//     in parallel using the exact production ContextGraph, RnntBeamState, and
//     BoostGateParams code.

#include "arch/gigaam/decoder.h"
#include "arch/gigaam/gigaam.h"
#include "transcribe.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <unordered_map>
#include <utility>
#include <vector>

namespace fs = std::filesystem;

namespace {

constexpr char kEncMagic[8] = { 'M', 'N', 'E', 'M', 'E', 'E', 'N', 'C' };
constexpr uint32_t kEncVersion = 1;

// ---------------------------------------------------------------------------
// Minimal self-contained JSON parser/writer (no external dependencies)
// ---------------------------------------------------------------------------
struct JsonVal {
    enum Type { Null, Bool, Num, Str, Arr, Obj } type = Null;
    bool                               b = false;
    double                             n = 0.0;
    std::string                        s;
    std::vector<JsonVal>               a;
    std::map<std::string, JsonVal>     o;

    const JsonVal * get(const std::string & k) const {
        if (type != Obj) {
            return nullptr;
        }
        auto it = o.find(k);
        return it == o.end() ? nullptr : &it->second;
    }

    std::string str_or(const std::string & k, const std::string & def = "") const {
        const JsonVal * v = get(k);
        return (v != nullptr && v->type == Str) ? v->s : def;
    }

    double num_or(const std::string & k, double def = 0.0) const {
        const JsonVal * v = get(k);
        return (v != nullptr && v->type == Num) ? v->n : def;
    }

    int int_or(const std::string & k, int def = 0) const {
        const JsonVal * v = get(k);
        return (v != nullptr && v->type == Num) ? static_cast<int>(std::llround(v->n)) : def;
    }

    bool bool_or(const std::string & k, bool def = false) const {
        const JsonVal * v = get(k);
        return (v != nullptr && v->type == Bool) ? v->b : def;
    }
};

class JsonParser {
  public:
    explicit JsonParser(const std::string & s) : s_(s) {}

    bool parse(JsonVal & out) {
        skip_ws();
        if (!parse_val(out)) {
            return false;
        }
        skip_ws();
        return pos_ == s_.size();
    }

  private:
    const std::string & s_;
    size_t              pos_ = 0;

    void skip_ws() {
        while (pos_ < s_.size() && (s_[pos_] == ' ' || s_[pos_] == '\t' || s_[pos_] == '\r' || s_[pos_] == '\n')) {
            ++pos_;
        }
    }

    bool parse_hex4(uint32_t & out) {
        if (pos_ + 4 > s_.size()) {
            return false;
        }
        out = 0;
        for (int i = 0; i < 4; ++i) {
            const char c = s_[pos_++];
            out <<= 4;
            if (c >= '0' && c <= '9') {
                out |= static_cast<uint32_t>(c - '0');
            } else if (c >= 'a' && c <= 'f') {
                out |= static_cast<uint32_t>(c - 'a' + 10);
            } else if (c >= 'A' && c <= 'F') {
                out |= static_cast<uint32_t>(c - 'A' + 10);
            } else {
                return false;
            }
        }
        return true;
    }

    static void append_utf8(std::string & out, uint32_t cp) {
        if (cp <= 0x7Fu) {
            out.push_back(static_cast<char>(cp));
        } else if (cp <= 0x7FFu) {
            out.push_back(static_cast<char>(0xC0u | (cp >> 6)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        } else if (cp <= 0xFFFFu) {
            out.push_back(static_cast<char>(0xE0u | (cp >> 12)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        } else {
            out.push_back(static_cast<char>(0xF0u | (cp >> 18)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 12) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
            out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
        }
    }

    bool parse_str(std::string & out) {
        if (pos_ >= s_.size() || s_[pos_] != '"') {
            return false;
        }
        ++pos_;
        out.clear();
        while (pos_ < s_.size()) {
            const char c = s_[pos_++];
            if (c == '"') {
                return true;
            }
            if (c == '\\') {
                if (pos_ >= s_.size()) {
                    return false;
                }
                const char e = s_[pos_++];
                switch (e) {
                    case '"': out.push_back('"'); break;
                    case '\\': out.push_back('\\'); break;
                    case '/': out.push_back('/'); break;
                    case 'b': out.push_back('\b'); break;
                    case 'f': out.push_back('\f'); break;
                    case 'n': out.push_back('\n'); break;
                    case 'r': out.push_back('\r'); break;
                    case 't': out.push_back('\t'); break;
                    case 'u': {
                        uint32_t cp = 0;
                        if (!parse_hex4(cp)) {
                            return false;
                        }
                        if (cp >= 0xD800u && cp <= 0xDBFFu && pos_ + 2 <= s_.size() && s_[pos_] == '\\' &&
                            s_[pos_ + 1] == 'u') {
                            pos_ += 2;
                            uint32_t lo = 0;
                            if (!parse_hex4(lo)) {
                                return false;
                            }
                            cp = 0x10000u + (((cp - 0xD800u) << 10) | (lo - 0xDC00u));
                        }
                        append_utf8(out, cp);
                        break;
                    }
                    default: return false;
                }
            } else {
                out.push_back(c);
            }
        }
        return false;
    }

    bool parse_num(double & out) {
        const char * start = s_.c_str() + pos_;
        char *       end   = nullptr;
        out                = std::strtod(start, &end);
        if (end == start) {
            return false;
        }
        pos_ = static_cast<size_t>(end - s_.c_str());
        return true;
    }

    bool parse_val(JsonVal & out) {
        skip_ws();
        if (pos_ >= s_.size()) {
            return false;
        }
        const char c = s_[pos_];
        if (c == '"') {
            out.type = JsonVal::Str;
            return parse_str(out.s);
        }
        if (c == '{') {
            out.type = JsonVal::Obj;
            ++pos_;
            skip_ws();
            if (pos_ < s_.size() && s_[pos_] == '}') {
                ++pos_;
                return true;
            }
            for (;;) {
                skip_ws();
                std::string key;
                if (!parse_str(key)) {
                    return false;
                }
                skip_ws();
                if (pos_ >= s_.size() || s_[pos_] != ':') {
                    return false;
                }
                ++pos_;
                JsonVal val;
                if (!parse_val(val)) {
                    return false;
                }
                out.o.emplace(std::move(key), std::move(val));
                skip_ws();
                if (pos_ >= s_.size()) {
                    return false;
                }
                if (s_[pos_] == ',') {
                    ++pos_;
                    continue;
                }
                if (s_[pos_] == '}') {
                    ++pos_;
                    return true;
                }
                return false;
            }
        }
        if (c == '[') {
            out.type = JsonVal::Arr;
            ++pos_;
            skip_ws();
            if (pos_ < s_.size() && s_[pos_] == ']') {
                ++pos_;
                return true;
            }
            for (;;) {
                JsonVal val;
                if (!parse_val(val)) {
                    return false;
                }
                out.a.push_back(std::move(val));
                skip_ws();
                if (pos_ >= s_.size()) {
                    return false;
                }
                if (s_[pos_] == ',') {
                    ++pos_;
                    continue;
                }
                if (s_[pos_] == ']') {
                    ++pos_;
                    return true;
                }
                return false;
            }
        }
        if (s_.compare(pos_, 4, "true") == 0) {
            out.type = JsonVal::Bool;
            out.b    = true;
            pos_ += 4;
            return true;
        }
        if (s_.compare(pos_, 5, "false") == 0) {
            out.type = JsonVal::Bool;
            out.b    = false;
            pos_ += 5;
            return true;
        }
        if (s_.compare(pos_, 4, "null") == 0) {
            out.type = JsonVal::Null;
            pos_ += 4;
            return true;
        }
        out.type = JsonVal::Num;
        return parse_num(out.n);
    }
};

std::string json_escape(const std::string & s) {
    std::string out;
    out.reserve(s.size() + 2);
    out.push_back('"');
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    out.push_back('"');
    return out;
}

// ---------------------------------------------------------------------------
// WAV reader (16 kHz mono PCM16) and .enc binary cache format
// ---------------------------------------------------------------------------
bool read_wav_f32(const std::string & path, std::vector<float> & out, int & sample_rate) {
    std::ifstream f(path, std::ios::binary);
    if (!f) {
        return false;
    }
    std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    if (bytes.size() < 44 || std::memcmp(bytes.data(), "RIFF", 4) != 0 ||
        std::memcmp(bytes.data() + 8, "WAVE", 4) != 0) {
        return false;
    }
    auto u16 = [&](size_t off) -> uint16_t {
        return static_cast<uint16_t>(bytes[off]) | (static_cast<uint16_t>(bytes[off + 1]) << 8);
    };
    auto u32 = [&](size_t off) -> uint32_t {
        return static_cast<uint32_t>(bytes[off]) | (static_cast<uint32_t>(bytes[off + 1]) << 8) |
               (static_cast<uint32_t>(bytes[off + 2]) << 16) | (static_cast<uint32_t>(bytes[off + 3]) << 24);
    };
    sample_rate       = 16000;
    uint16_t channels = 1;
    uint16_t bps      = 16;
    size_t   off      = 12;
    while (off + 8 <= bytes.size()) {
        const uint32_t sz = u32(off + 4);
        if (std::memcmp(bytes.data() + off, "fmt ", 4) == 0 && sz >= 16 && off + 8 + 16 <= bytes.size()) {
            channels    = u16(off + 10);
            sample_rate = static_cast<int>(u32(off + 12));
            bps         = u16(off + 22);
        } else if (std::memcmp(bytes.data() + off, "data", 4) == 0) {
            if (bps != 16 || channels == 0) {
                return false;
            }
            const size_t start = off + 8;
            const size_t end   = std::min(start + static_cast<size_t>(sz), bytes.size());
            const size_t frame_bytes = static_cast<size_t>(channels) * 2;
            const size_t n_frames    = (end - start) / frame_bytes;
            out.resize(n_frames);
            for (size_t i = 0; i < n_frames; ++i) {
                int32_t acc = 0;
                for (uint16_t ch = 0; ch < channels; ++ch) {
                    const size_t p = start + i * frame_bytes + ch * 2;
                    acc += static_cast<int16_t>(u16(p));
                }
                out[i] = static_cast<float>(acc) / (32768.0f * static_cast<float>(channels));
            }
            return true;
        }
        off += 8 + static_cast<size_t>(sz) + (sz & 1u);
    }
    return false;
}

struct EncCache {
    int32_t              T_enc   = 0;
    int32_t              d_model = 0;
    std::vector<int32_t> chunk_frames;
    std::vector<float>   data;
};

bool write_enc_file(const fs::path & path, const EncCache & enc) {
    fs::create_directories(path.parent_path());
    std::ofstream f(path, std::ios::binary);
    if (!f) {
        return false;
    }
    const uint32_t ver      = kEncVersion;
    const uint32_t n_chunks = static_cast<uint32_t>(enc.chunk_frames.size());
    f.write(kEncMagic, 8);
    f.write(reinterpret_cast<const char *>(&ver), sizeof(ver));
    f.write(reinterpret_cast<const char *>(&enc.T_enc), sizeof(enc.T_enc));
    f.write(reinterpret_cast<const char *>(&enc.d_model), sizeof(enc.d_model));
    f.write(reinterpret_cast<const char *>(&n_chunks), sizeof(n_chunks));
    if (n_chunks > 0) {
        f.write(reinterpret_cast<const char *>(enc.chunk_frames.data()),
                static_cast<std::streamsize>(n_chunks * sizeof(int32_t)));
    }
    const size_t n_floats = static_cast<size_t>(enc.T_enc) * static_cast<size_t>(enc.d_model);
    if (n_floats > 0) {
        f.write(reinterpret_cast<const char *>(enc.data.data()),
                static_cast<std::streamsize>(n_floats * sizeof(float)));
    }
    return f.good();
}

bool read_enc_file(const fs::path & path, EncCache & enc) {
    std::ifstream f(path, std::ios::binary);
    if (!f) {
        return false;
    }
    char     magic[8];
    uint32_t ver      = 0;
    uint32_t n_chunks = 0;
    f.read(magic, 8);
    f.read(reinterpret_cast<char *>(&ver), sizeof(ver));
    f.read(reinterpret_cast<char *>(&enc.T_enc), sizeof(enc.T_enc));
    f.read(reinterpret_cast<char *>(&enc.d_model), sizeof(enc.d_model));
    f.read(reinterpret_cast<char *>(&n_chunks), sizeof(n_chunks));
    if (!f || std::memcmp(magic, kEncMagic, 8) != 0 || ver != kEncVersion || enc.T_enc < 0 || enc.d_model <= 0) {
        return false;
    }
    enc.chunk_frames.resize(n_chunks);
    if (n_chunks > 0) {
        f.read(reinterpret_cast<char *>(enc.chunk_frames.data()),
               static_cast<std::streamsize>(n_chunks * sizeof(int32_t)));
    }
    const size_t n_floats = static_cast<size_t>(enc.T_enc) * static_cast<size_t>(enc.d_model);
    enc.data.resize(n_floats);
    if (n_floats > 0) {
        f.read(reinterpret_cast<char *>(enc.data.data()), static_cast<std::streamsize>(n_floats * sizeof(float)));
    }
    return f.good();
}

// ---------------------------------------------------------------------------
// Argument parsing
// ---------------------------------------------------------------------------
std::map<std::string, std::string> parse_flags(int argc, char ** argv, int start_idx) {
    std::map<std::string, std::string> out;
    for (int i = start_idx; i < argc; ++i) {
        std::string a = argv[i];
        if (a.rfind("--", 0) == 0) {
            const auto eq = a.find('=');
            if (eq != std::string::npos) {
                out[a.substr(2, eq - 2)] = a.substr(eq + 1);
            } else if (i + 1 < argc && std::string(argv[i + 1]).rfind("--", 0) != 0) {
                out[a.substr(2)] = argv[++i];
            } else {
                out[a.substr(2)] = "1";
            }
        }
    }
    return out;
}

std::string require_flag(const std::map<std::string, std::string> & flags, const std::string & name) {
    auto it = flags.find(name);
    if (it == flags.end() || it->second.empty()) {
        std::cerr << "Missing required flag --" << name << "\n";
        std::exit(2);
    }
    return it->second;
}

// ---------------------------------------------------------------------------
// Subcommand: encode
// ---------------------------------------------------------------------------
int cmd_encode(const std::map<std::string, std::string> & flags) {
    const std::string model_path    = require_flag(flags, "model");
    const std::string manifest_path = require_flag(flags, "manifest");
    const fs::path    cache_dir     = require_flag(flags, "cache-dir");
    const int         threads       = flags.count("threads") ? std::max(1, std::atoi(flags.at("threads").c_str())) : 4;
    const int         chunk_ms      = flags.count("chunk-ms") ? std::max(10, std::atoi(flags.at("chunk-ms").c_str())) : 100;
    const bool        overwrite     = flags.count("overwrite") && flags.at("overwrite") != "0";
    const bool        offline_only  = flags.count("offline-only") && flags.at("offline-only") != "0";
    const bool        stream_only   = flags.count("stream-only") && flags.at("stream-only") != "0";
    if (flags.count("stream-context-ms")) {
        setenv("TRANSCRIBE_GIGAAM_STREAM_CONTEXT_MS", flags.at("stream-context-ms").c_str(), 1);
    }

    transcribe_session_params sp;
    transcribe_session_params_init(&sp);
    sp.n_threads = threads;

    transcribe_session * session = nullptr;
    const auto           open_st = transcribe_open(model_path.c_str(), nullptr, &sp, &session);
    if (open_st != TRANSCRIBE_OK || session == nullptr) {
        std::cerr << "Failed to open model: " << transcribe_status_string(open_st) << "\n";
        return 1;
    }

    auto * gc = static_cast<transcribe::gigaam::GigaamSession *>(session);
    auto * gm = static_cast<transcribe::gigaam::GigaamModel *>(gc->model);
    const int D = gm->hparams.enc_d_model;

    fs::create_directories(cache_dir / "offline");
    fs::create_directories(cache_dir / "stream");

    std::ifstream in(manifest_path);
    if (!in) {
        std::cerr << "Failed to open manifest: " << manifest_path << "\n";
        transcribe_session_free(session);
        return 1;
    }

    std::unordered_map<std::string, bool> done_wav;
    std::string                           line;
    int                                   count = 0;
    double                                total_audio_s = 0.0;
    double                                total_off_s   = 0.0;
    double                                total_str_s   = 0.0;
    const int                             chunk_samples = std::max(1, 16000 * chunk_ms / 1000);

    while (std::getline(in, line)) {
        if (line.empty()) {
            continue;
        }
        JsonVal obj;
        if (!JsonParser(line).parse(obj) || obj.type != JsonVal::Obj) {
            std::cerr << "Invalid JSONL line in manifest\n";
            transcribe_session_free(session);
            return 1;
        }
        const std::string clip_id = obj.str_or("clip_id", obj.str_or("id"));
        std::string       wav_path = obj.str_or("wav_path");
        if (clip_id.empty() || wav_path.empty()) {
            continue;
        }
        if (!fs::path(wav_path).is_absolute()) {
            wav_path = (fs::path(manifest_path).parent_path() / wav_path).string();
        }
        if (done_wav.count(clip_id)) {
            continue;
        }
        done_wav[clip_id] = true;

        const fs::path off_path = cache_dir / "offline" / (clip_id + ".enc");
        const fs::path str_path = cache_dir / "stream" / (clip_id + ".enc");
        const bool need_off = !stream_only && (overwrite || !fs::exists(off_path));
        const bool need_str = !offline_only && (overwrite || !fs::exists(str_path));
        if (!need_off && !need_str) {
            continue;
        }

        std::vector<float> pcm;
        int                sr = 16000;
        if (!read_wav_f32(wav_path, pcm, sr) || sr != 16000 || pcm.empty()) {
            std::cerr << "Failed to read 16kHz WAV: " << wav_path << "\n";
            transcribe_session_free(session);
            return 1;
        }
        total_audio_s += static_cast<double>(pcm.size()) / 16000.0;

        if (need_off) {
            const auto t0 = std::chrono::steady_clock::now();
            const auto st = transcribe_run(session, pcm.data(), static_cast<int>(pcm.size()), nullptr);
            const auto t1 = std::chrono::steady_clock::now();
            if (st != TRANSCRIBE_OK) {
                std::cerr << "transcribe_run failed on " << clip_id << ": " << transcribe_status_string(st) << "\n";
                transcribe_session_free(session);
                return 1;
            }
            total_off_s += std::chrono::duration<double>(t1 - t0).count();
            EncCache enc;
            enc.d_model = D;
            enc.T_enc   = static_cast<int32_t>(gc->enc_host.size() / static_cast<size_t>(D));
            enc.chunk_frames.push_back(enc.T_enc);
            enc.data = gc->enc_host;
            if (!write_enc_file(off_path, enc)) {
                std::cerr << "Failed to write " << off_path << "\n";
                transcribe_session_free(session);
                return 1;
            }
        }

        if (need_str) {
            const auto t0 = std::chrono::steady_clock::now();
            const auto st_b = transcribe_stream_begin(session, nullptr, nullptr);
            if (st_b != TRANSCRIBE_OK) {
                std::cerr << "transcribe_stream_begin failed on " << clip_id << ": "
                          << transcribe_status_string(st_b) << "\n";
                transcribe_session_free(session);
                return 1;
            }
            gc->stream.record_enc  = true;
            gc->stream.skip_decode = true;
            gc->stream.recorded_chunk_frames.clear();
            gc->stream.recorded_enc.clear();
            for (size_t off = 0; off < pcm.size(); off += static_cast<size_t>(chunk_samples)) {
                const int n = static_cast<int>(std::min<size_t>(chunk_samples, pcm.size() - off));
                if (auto st_f = transcribe_stream_feed(session, pcm.data() + off, n, nullptr);
                    st_f != TRANSCRIBE_OK) {
                    std::cerr << "transcribe_stream_feed failed on " << clip_id << ": "
                              << transcribe_status_string(st_f) << "\n";
                    transcribe_session_free(session);
                    return 1;
                }
            }
            if (auto st_fin = transcribe_stream_finalize(session, nullptr); st_fin != TRANSCRIBE_OK) {
                std::cerr << "transcribe_stream_finalize failed on " << clip_id << ": "
                          << transcribe_status_string(st_fin) << "\n";
                transcribe_session_free(session);
                return 1;
            }
            const auto t1 = std::chrono::steady_clock::now();
            total_str_s += std::chrono::duration<double>(t1 - t0).count();

            EncCache enc;
            enc.d_model = D;
            enc.T_enc   = static_cast<int32_t>(gc->stream.recorded_enc.size() / static_cast<size_t>(D));
            enc.chunk_frames.assign(gc->stream.recorded_chunk_frames.begin(),
                                    gc->stream.recorded_chunk_frames.end());
            enc.data = std::move(gc->stream.recorded_enc);
            gc->stream.record_enc  = false;
            gc->stream.skip_decode = false;
            gc->stream.recorded_chunk_frames.clear();
            if (!write_enc_file(str_path, enc)) {
                std::cerr << "Failed to write " << str_path << "\n";
                transcribe_session_free(session);
                return 1;
            }
        }

        ++count;
        if (count % 50 == 0) {
            std::cerr << "Encoded " << count << " clips...\n";
        }
    }

    transcribe_session_free(session);
    std::cout << "{\"encoded\":" << count << ",\"audio_s\":" << total_audio_s
              << ",\"offline_s\":" << total_off_s << ",\"stream_enc_s\":" << total_str_s
              << ",\"offline_rtf\":" << (total_audio_s > 0 ? total_off_s / total_audio_s : 0.0)
              << ",\"stream_enc_rtf\":" << (total_audio_s > 0 ? total_str_s / total_audio_s : 0.0) << "}\n";
    return 0;
}

// ---------------------------------------------------------------------------
// Subcommand: eval
// ---------------------------------------------------------------------------
struct VocabSlice {
    int                      from_frame = 0;
    std::vector<std::string> terms;
};

struct EvalJob {
    std::string             id;
    std::string             mode;  // "offline" or "stream"
    std::string             enc_file;
    std::vector<VocabSlice> schedule;
};

struct EvalConfig {
    std::string                        id;
    int                                beam_size      = 4;
    float                              word_boost     = 1.0f;
    float                              phrase_boost   = 0.5f;
    float                              min_word_boost = 3.0f;
    float                              bigram_bonus   = 0.3f;
    float                              ilm_weight     = 0.3f;
    int                                ilm_mode       = 0;
    transcribe::gigaam::BoostGateParams gate;
};

std::string decode_tokens_trimmed(const transcribe::Tokenizer & tok, const std::vector<int> & tokens) {
    std::string text = tok.decode(tokens.data(), static_cast<int>(tokens.size()));
    if (!text.empty() && text.front() == ' ') {
        text.erase(text.begin());
    }
    while (!text.empty() && text.back() == ' ') {
        text.pop_back();
    }
    return text;
}

int cmd_eval(const std::map<std::string, std::string> & flags) {
    const std::string model_path   = require_flag(flags, "model");
    const std::string jobs_path    = require_flag(flags, "jobs");
    const fs::path    cache_dir    = require_flag(flags, "cache-dir");
    const std::string configs_path = require_flag(flags, "configs");
    const std::string out_path     = require_flag(flags, "out");
    const int         threads      = flags.count("threads") ? std::max(1, std::atoi(flags.at("threads").c_str())) : 4;
    const bool        emit_tokens  = flags.count("emit-tokens") && flags.at("emit-tokens") != "0";

    std::vector<EvalJob> jobs;
    {
        std::ifstream f(jobs_path);
        if (!f) {
            std::cerr << "Failed to open jobs: " << jobs_path << "\n";
            return 1;
        }
        std::string line;
        while (std::getline(f, line)) {
            if (line.empty()) {
                continue;
            }
            JsonVal obj;
            if (!JsonParser(line).parse(obj) || obj.type != JsonVal::Obj) {
                std::cerr << "Invalid job JSONL line\n";
                return 1;
            }
            EvalJob job;
            job.id       = obj.str_or("id");
            job.mode     = obj.str_or("mode", "offline");
            job.enc_file = obj.str_or("enc_file");
            if (const JsonVal * sched = obj.get("vocab_schedule"); sched != nullptr && sched->type == JsonVal::Arr) {
                for (const JsonVal & item : sched->a) {
                    VocabSlice vs;
                    vs.from_frame = item.int_or("from_frame", 0);
                    if (const JsonVal * tarr = item.get("terms"); tarr != nullptr && tarr->type == JsonVal::Arr) {
                        for (const JsonVal & tv : tarr->a) {
                            if (tv.type == JsonVal::Str && !tv.s.empty()) {
                                vs.terms.push_back(tv.s);
                            }
                        }
                    }
                    job.schedule.push_back(std::move(vs));
                }
            }
            std::sort(job.schedule.begin(), job.schedule.end(),
                      [](const VocabSlice & a, const VocabSlice & b) { return a.from_frame < b.from_frame; });
            jobs.push_back(std::move(job));
        }
    }

    std::vector<EvalConfig> configs;
    {
        std::ifstream f(configs_path);
        if (!f) {
            std::cerr << "Failed to open configs: " << configs_path << "\n";
            return 1;
        }
        std::string line;
        while (std::getline(f, line)) {
            if (line.empty()) {
                continue;
            }
            JsonVal obj;
            if (!JsonParser(line).parse(obj) || obj.type != JsonVal::Obj) {
                std::cerr << "Invalid config JSONL line\n";
                return 1;
            }
            EvalConfig cfg;
            cfg.id                  = obj.str_or("id");
            cfg.beam_size           = obj.int_or("beam_size", 4);
            cfg.word_boost          = static_cast<float>(obj.num_or("word_boost", 1.0));
            cfg.phrase_boost        = static_cast<float>(obj.num_or("phrase_boost", 0.5));
            cfg.min_word_boost      = static_cast<float>(obj.num_or("min_word_boost", 3.0));
            cfg.bigram_bonus        = static_cast<float>(obj.num_or("bigram_bonus", 0.3));
            cfg.ilm_weight          = static_cast<float>(obj.num_or("ilm_weight", 0.3));
            cfg.ilm_mode            = obj.int_or("ilm_mode", 0);
            cfg.gate.acoustic_floor          = static_cast<float>(obj.num_or("acoustic_floor", 0.0));
            cfg.gate.continuation_floor      = static_cast<float>(obj.num_or("continuation_floor", 0.0));
            cfg.gate.continuation_intra_only = obj.bool_or("continuation_intra_only", false);
            cfg.gate.margin_gate             = static_cast<float>(obj.num_or("margin_gate", 0.0));
            cfg.gate.entropy_gate            = static_cast<float>(obj.num_or("entropy_gate", 0.0));
            cfg.gate.gate_ilm                = obj.bool_or("gate_ilm", true);
            configs.push_back(std::move(cfg));
        }
    }

    // Load model once (single thread for load; workers only touch read-only
    // HostDecoderWeights + Tokenizer + GigaamHParams).
    transcribe_session_params sp;
    transcribe_session_params_init(&sp);
    sp.n_threads = 1;
    transcribe_session * session = nullptr;
    if (auto st = transcribe_open(model_path.c_str(), nullptr, &sp, &session); st != TRANSCRIBE_OK || !session) {
        std::cerr << "Failed to open model: " << transcribe_status_string(st) << "\n";
        return 1;
    }
    auto * gc = static_cast<transcribe::gigaam::GigaamSession *>(session);
    auto * gm = static_cast<transcribe::gigaam::GigaamModel *>(gc->model);

    // Preload unique .enc files referenced by jobs.
    std::unordered_map<std::string, EncCache> enc_map;
    for (const EvalJob & job : jobs) {
        if (enc_map.count(job.enc_file)) {
            continue;
        }
        EncCache enc;
        const fs::path p = fs::path(job.enc_file).is_absolute() ? fs::path(job.enc_file) : (cache_dir / job.enc_file);
        if (!read_enc_file(p, enc)) {
            std::cerr << "Failed to read enc file: " << p << "\n";
            transcribe_session_free(session);
            return 1;
        }
        enc_map.emplace(job.enc_file, std::move(enc));
    }

    // Pre-build ContextGraph per (config, job, slice) inside workers OR cache
    // by job index across configs? ContextGraph depends on boost scores, so
    // each worker loops over configs x jobs with its own ContextGraph cache.
    const size_t n_total = configs.size() * jobs.size();
    std::vector<std::string> results(n_total);
    std::atomic<size_t> next_idx{ 0 };

    // Work item ordering: outer = config, inner = job (maximizes reuse when
    // jobs share the same .enc and avoids storing graphs across configs).
    auto worker_fn = [&]() {
        std::vector<int> tokens;
        std::vector<int> frames;
        for (;;) {
            const size_t idx = next_idx.fetch_add(1);
            if (idx >= n_total) {
                break;
            }
            const EvalConfig & cfg = configs[idx / jobs.size()];
            const EvalJob &    job = jobs[idx % jobs.size()];
            const EncCache &   enc = enc_map.at(job.enc_file);
            const int          D   = enc.d_model;

            const auto t0 = std::chrono::steady_clock::now();
            if (job.mode == "stream") {
                const bool boost_on = (cfg.word_boost > 0.0f || cfg.phrase_boost > 0.0f);
                transcribe::gigaam::ContextGraph ctx;
                const transcribe::gigaam::ContextGraph * active_ctx = nullptr;
                size_t sched_i = 0;

                if (cfg.beam_size <= 1) {
                    transcribe::gigaam::RnntDecodeState dec;
                    tokens.clear();
                    frames.clear();
                    int frame_pos = 0;
                    for (int32_t cf : enc.chunk_frames) {
                        while (sched_i < job.schedule.size() && job.schedule[sched_i].from_frame <= frame_pos) {
                            const auto & terms = job.schedule[sched_i].terms;
                            if (boost_on && !terms.empty()) {
                                transcribe::gigaam::build_vocabulary_context_graph(
                                    gm, terms, cfg.word_boost, cfg.phrase_boost, cfg.min_word_boost, cfg.bigram_bonus,
                                    ctx);
                                active_ctx = ctx.empty() ? nullptr : &ctx;
                            } else {
                                active_ctx = nullptr;
                            }
                            dec.ctx_state = transcribe::gigaam::ContextGraph::root;
                            ++sched_i;
                        }
                        transcribe::gigaam::decode_rnnt_stream(
                            gm->host_decoder, gm->hparams, enc.data.data() + static_cast<size_t>(frame_pos) * D, cf,
                            /*max_symbols=*/10, dec, tokens, frames, active_ctx);
                        frame_pos += cf;
                    }
                } else {
                    transcribe::gigaam::RnntBeamState bs;
                    int                                frame_pos = 0;
                    bool                               had_ctx   = false;
                    // Initialize beam state with initial schedule slice if present.
                    while (sched_i < job.schedule.size() && job.schedule[sched_i].from_frame <= 0) {
                        const auto & terms = job.schedule[sched_i].terms;
                        if (boost_on && !terms.empty()) {
                            transcribe::gigaam::build_vocabulary_context_graph(
                                gm, terms, cfg.word_boost, cfg.phrase_boost, cfg.min_word_boost, cfg.bigram_bonus, ctx);
                            active_ctx = ctx.empty() ? nullptr : &ctx;
                        } else {
                            active_ctx = nullptr;
                        }
                        had_ctx = (active_ctx != nullptr);
                        ++sched_i;
                    }
                    const bool init_ilm = (cfg.ilm_weight > 0.0f) && (cfg.ilm_mode == 1 || had_ctx);
                    bs.init(gm->hparams, cfg.beam_size, init_ilm);
                    for (int32_t cf : enc.chunk_frames) {
                        while (sched_i < job.schedule.size() && job.schedule[sched_i].from_frame <= frame_pos) {
                            const bool prev_ctx = (active_ctx != nullptr && !active_ctx->empty());
                            const bool prev_ilm = (cfg.ilm_weight > 0.0f) && (cfg.ilm_mode == 1 || prev_ctx);
                            bs.reset_context(prev_ctx, prev_ilm, cfg.ilm_mode);
                            const auto & terms = job.schedule[sched_i].terms;
                            if (boost_on && !terms.empty()) {
                                transcribe::gigaam::build_vocabulary_context_graph(
                                    gm, terms, cfg.word_boost, cfg.phrase_boost, cfg.min_word_boost, cfg.bigram_bonus,
                                    ctx);
                                active_ctx = ctx.empty() ? nullptr : &ctx;
                            } else {
                                active_ctx = nullptr;
                            }
                            ++sched_i;
                        }
                        bs.step(gm->host_decoder, gm->hparams, enc.data.data() + static_cast<size_t>(frame_pos) * D,
                                cf, gm->hparams.rnnt_max_symbols, cfg.beam_size, active_ctx, cfg.ilm_weight,
                                cfg.ilm_mode, cfg.gate);
                        frame_pos += cf;
                    }
                    const bool final_ctx = (active_ctx != nullptr && !active_ctx->empty());
                    const bool final_ilm = (cfg.ilm_weight > 0.0f) && (cfg.ilm_mode == 1 || final_ctx);
                    bs.extract_best(active_ctx, final_ilm, cfg.ilm_mode, tokens, frames);
                }
            } else {
                const bool boost_on = (cfg.word_boost > 0.0f || cfg.phrase_boost > 0.0f);
                transcribe::gigaam::ContextGraph ctx;
                const transcribe::gigaam::ContextGraph * active_ctx = nullptr;
                if (boost_on && !job.schedule.empty() && !job.schedule.front().terms.empty()) {
                    transcribe::gigaam::build_vocabulary_context_graph(
                        gm, job.schedule.front().terms, cfg.word_boost, cfg.phrase_boost, cfg.min_word_boost,
                        cfg.bigram_bonus, ctx);
                    active_ctx = ctx.empty() ? nullptr : &ctx;
                }
                transcribe::gigaam::decode_rnnt_beam(gm->host_decoder, gm->hparams, enc.data.data(), enc.T_enc,
                                                     gm->hparams.rnnt_max_symbols, cfg.beam_size, tokens, frames,
                                                     active_ctx, cfg.ilm_weight, cfg.ilm_mode, cfg.gate);
            }
            const auto t1 = std::chrono::steady_clock::now();
            const double decode_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
            const std::string transcript = decode_tokens_trimmed(gm->tok, tokens);

            std::ostringstream oss;
            oss << "{\"config_id\":" << json_escape(cfg.id)
                << ",\"job_id\":" << json_escape(job.id)
                << ",\"mode\":" << json_escape(job.mode)
                << ",\"transcript\":" << json_escape(transcript)
                << ",\"decode_ms\":" << decode_ms;
            if (emit_tokens) {
                oss << ",\"token_texts\":[";
                for (size_t ti = 0; ti < tokens.size(); ++ti) {
                    if (ti > 0) {
                        oss << ",";
                    }
                    oss << json_escape(gm->tok.token(tokens[ti]));
                }
                oss << "],\"token_frames\":[";
                for (size_t fi = 0; fi < frames.size(); ++fi) {
                    if (fi > 0) {
                        oss << ",";
                    }
                    oss << frames[fi];
                }
                oss << "]";
            }
            oss << "}";
            results[idx] = oss.str();
        }
    };

    const auto wall0 = std::chrono::steady_clock::now();
    std::vector<std::thread> pool;
    const int n_workers = std::min<int>(threads, std::max<int>(1, static_cast<int>(n_total)));
    pool.reserve(static_cast<size_t>(n_workers));
    for (int i = 0; i < n_workers; ++i) {
        pool.emplace_back(worker_fn);
    }
    for (auto & th : pool) {
        th.join();
    }
    const auto wall1 = std::chrono::steady_clock::now();
    const double wall_s = std::chrono::duration<double>(wall1 - wall0).count();

    fs::create_directories(fs::path(out_path).parent_path().empty() ? fs::path(".") : fs::path(out_path).parent_path());
    std::ofstream out(out_path);
    if (!out) {
        std::cerr << "Failed to open output: " << out_path << "\n";
        transcribe_session_free(session);
        return 1;
    }
    for (const std::string & r : results) {
        out << r << "\n";
    }
    out.close();
    transcribe_session_free(session);
    std::cerr << "Evaluated " << n_total << " (config x job) items in " << wall_s << "s across " << n_workers
              << " thread(s).\n";
    return 0;
}

// ---------------------------------------------------------------------------
// Subcommand: rescore
// ---------------------------------------------------------------------------
struct RescoreSpanRow {
    std::string span_id;
    std::string enc_file;
    int64_t     t0_ms = 0;
    int64_t     t1_ms = 0;
    std::string left_context;
    std::string expected_span;
    std::string heard_span;
    std::string right_context;
};

std::vector<float> parse_float_list(const std::string & s, const std::vector<float> & def) {
    if (s.empty()) {
        return def;
    }
    std::vector<float> out;
    std::stringstream  ss(s);
    std::string        item;
    while (std::getline(ss, item, ',')) {
        if (!item.empty()) {
            out.push_back(static_cast<float>(std::strtod(item.c_str(), nullptr)));
        }
    }
    return out.empty() ? def : out;
}

bool encode_span_parts(const transcribe::gigaam::GigaamModel * gm,
                       const std::string &                     left_ctx,
                       const std::string &                     mid_span,
                       const std::string &                     right_ctx,
                       std::vector<int32_t> &                  out_tokens,
                       int &                                   out_mid_start,
                       int &                                   out_mid_end) {
    out_tokens.clear();
    out_mid_start = 0;
    out_mid_end   = 0;

    auto append_part = [&](const std::string & part) -> bool {
        if (part.empty()) {
            return true;
        }
        std::vector<int32_t> ids;
        if (gm->tok.encode_sentencepiece_bpe(part, ids, 0, -1, /*remove_extra_whitespaces=*/true) != TRANSCRIBE_OK) {
            return false;
        }
        for (int32_t id : ids) {
            if (gm->tok.is_unknown(id)) {
                return false;
            }
        }
        out_tokens.insert(out_tokens.end(), ids.begin(), ids.end());
        return true;
    };

    if (!append_part(left_ctx)) {
        return false;
    }
    out_mid_start = static_cast<int>(out_tokens.size());
    if (!append_part(mid_span)) {
        return false;
    }
    out_mid_end = static_cast<int>(out_tokens.size());
    if (!append_part(right_ctx)) {
        return false;
    }
    return true;
}

int cmd_rescore(const std::map<std::string, std::string> & flags) {
    const std::string        model_path = require_flag(flags, "model");
    const std::string        spans_path = require_flag(flags, "spans");
    const fs::path           cache_dir  = require_flag(flags, "cache-dir");
    const std::string        out_path   = require_flag(flags, "out");
    const int                threads    = flags.count("threads") ? std::max(1, std::atoi(flags.at("threads").c_str())) : 4;
    const std::vector<float> ilm_weights =
        parse_float_list(flags.count("ilm-weights") ? flags.at("ilm-weights") : "", { 0.0f, 0.2f, 0.4f });

    std::vector<RescoreSpanRow> spans;
    {
        std::ifstream f(spans_path);
        if (!f) {
            std::cerr << "Failed to open spans: " << spans_path << "\n";
            return 1;
        }
        std::string line;
        while (std::getline(f, line)) {
            if (line.empty()) {
                continue;
            }
            JsonVal obj;
            if (!JsonParser(line).parse(obj) || obj.type != JsonVal::Obj) {
                std::cerr << "Invalid span JSONL line\n";
                return 1;
            }
            RescoreSpanRow r;
            r.span_id       = obj.str_or("span_id");
            r.enc_file      = obj.str_or("enc_file");
            r.t0_ms         = static_cast<int64_t>(std::llround(obj.num_or("t0_ms", 0.0)));
            r.t1_ms         = static_cast<int64_t>(std::llround(obj.num_or("t1_ms", 0.0)));
            r.left_context  = obj.str_or("left_context");
            r.expected_span = obj.str_or("expected_span");
            r.heard_span    = obj.str_or("heard_span");
            r.right_context = obj.str_or("right_context");
            if (r.span_id.empty() || r.enc_file.empty() || r.expected_span.empty()) {
                continue;
            }
            spans.push_back(std::move(r));
        }
    }

    transcribe_session_params sp;
    transcribe_session_params_init(&sp);
    sp.n_threads                 = 1;
    transcribe_session * session = nullptr;
    if (auto st = transcribe_open(model_path.c_str(), nullptr, &sp, &session); st != TRANSCRIBE_OK || !session) {
        std::cerr << "Failed to open model: " << transcribe_status_string(st) << "\n";
        return 1;
    }
    auto * gc = static_cast<transcribe::gigaam::GigaamSession *>(session);
    auto * gm = static_cast<transcribe::gigaam::GigaamModel *>(gc->model);

    std::unordered_map<std::string, EncCache> enc_map;
    for (const RescoreSpanRow & row : spans) {
        if (enc_map.count(row.enc_file)) {
            continue;
        }
        EncCache enc;
        const fs::path p = fs::path(row.enc_file).is_absolute() ? fs::path(row.enc_file) : (cache_dir / row.enc_file);
        if (!read_enc_file(p, enc)) {
            std::cerr << "Failed to read enc file: " << p << "\n";
            transcribe_session_free(session);
            return 1;
        }
        enc_map.emplace(row.enc_file, std::move(enc));
    }

    const int64_t            frame_ms = std::max<int64_t>(1, gm->hparams.stream_frame_ms);
    const size_t             n_total  = spans.size() * ilm_weights.size();
    std::vector<std::string> results(n_total);
    std::atomic<size_t>      next_idx{ 0 };

    auto worker_fn = [&]() {
        std::vector<int32_t> exp_tokens;
        std::vector<int32_t> hyp_tokens;
        for (;;) {
            const size_t idx = next_idx.fetch_add(1);
            if (idx >= n_total) {
                break;
            }
            const RescoreSpanRow & row = spans[idx / ilm_weights.size()];
            const float            ilm = ilm_weights[idx % ilm_weights.size()];
            const EncCache &       enc = enc_map.at(row.enc_file);

            const int f0 = std::max(0, std::min(static_cast<int>(std::max<int64_t>(0, row.t0_ms) / frame_ms), enc.T_enc));
            int       f1 = std::max(
                0, std::min(static_cast<int>((std::max<int64_t>(row.t0_ms, row.t1_ms) + frame_ms - 1) / frame_ms), enc.T_enc));
            if (f1 - f0 > 150) {
                f1 = f0 + 150;
            }
            const int n_frames = f1 - f0;

            int exp_s = 0, exp_e = 0, hyp_s = 0, hyp_e = 0;
            if (n_frames <= 0 ||
                !encode_span_parts(gm, row.left_context, row.expected_span, row.right_context, exp_tokens, exp_s,
                                   exp_e) ||
                !encode_span_parts(gm, row.left_context, row.heard_span, row.right_context, hyp_tokens, hyp_s, hyp_e)) {
                std::ostringstream oss;
                oss << "{\"span_id\":" << json_escape(row.span_id)
                    << ",\"ilm_weight\":" << ilm
                    << ",\"ok\":false}";
                results[idx] = oss.str();
                continue;
            }

            const float * slice = enc.data.data() + static_cast<size_t>(f0) * static_cast<size_t>(enc.d_model);
            transcribe::gigaam::RnntSequenceScore s_exp{};
            transcribe::gigaam::RnntSequenceScore s_hyp{};
            const auto t0 = std::chrono::steady_clock::now();
            const auto st_e = transcribe::gigaam::score_rnnt_sequence(gm->host_decoder, gm->hparams, slice, n_frames,
                                                                      exp_tokens, exp_s, exp_e, ilm, s_exp);
            const auto st_h = transcribe::gigaam::score_rnnt_sequence(gm->host_decoder, gm->hparams, slice, n_frames,
                                                                      hyp_tokens, hyp_s, hyp_e, ilm, s_hyp);
            const auto t1 = std::chrono::steady_clock::now();
            const double rescore_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();

            std::ostringstream oss;
            if (st_e != TRANSCRIBE_OK || st_h != TRANSCRIBE_OK) {
                oss << "{\"span_id\":" << json_escape(row.span_id)
                    << ",\"ilm_weight\":" << ilm
                    << ",\"ok\":false}";
            } else {
                const float delta = s_exp.forward_score - s_hyp.forward_score;
                oss << "{\"span_id\":" << json_escape(row.span_id)
                    << ",\"ilm_weight\":" << ilm
                    << ",\"ok\":true"
                    << ",\"expected_score\":" << s_exp.forward_score
                    << ",\"heard_score\":" << s_hyp.forward_score
                    << ",\"delta_score\":" << delta
                    << ",\"expected_min_token_logp\":" << s_exp.min_token_logp
                    << ",\"heard_min_token_logp\":" << s_hyp.min_token_logp
                    << ",\"n_expected_tokens\":" << (exp_e - exp_s)
                    << ",\"n_heard_tokens\":" << (hyp_e - hyp_s)
                    << ",\"n_frames\":" << n_frames
                    << ",\"rescore_ms\":" << rescore_ms << "}";
            }
            results[idx] = oss.str();
        }
    };

    const auto wall0 = std::chrono::steady_clock::now();
    std::vector<std::thread> pool;
    const int n_workers = std::min<int>(threads, std::max<int>(1, static_cast<int>(n_total)));
    if (n_total > 0) {
        pool.reserve(static_cast<size_t>(n_workers));
        for (int i = 0; i < n_workers; ++i) {
            pool.emplace_back(worker_fn);
        }
        for (auto & th : pool) {
            th.join();
        }
    }
    const auto wall1 = std::chrono::steady_clock::now();
    const double wall_s = std::chrono::duration<double>(wall1 - wall0).count();

    fs::create_directories(fs::path(out_path).parent_path().empty() ? fs::path(".") : fs::path(out_path).parent_path());
    std::ofstream out(out_path);
    if (!out) {
        std::cerr << "Failed to open output: " << out_path << "\n";
        transcribe_session_free(session);
        return 1;
    }
    for (const std::string & r : results) {
        out << r << "\n";
    }
    out.close();
    transcribe_session_free(session);
    std::cerr << "Rescored " << n_total << " (span x ilm) items in " << wall_s << "s across " << n_workers
              << " thread(s).\n";
    return 0;
}

}  // namespace

int main(int argc, char ** argv) {
    if (argc < 2) {
        std::cerr << "Usage: mneme_gigaam_eval <encode|eval|rescore> [flags...]\n";
        return 2;
    }
    const std::string cmd   = argv[1];
    const auto        flags = parse_flags(argc, argv, 2);
    if (cmd == "encode") {
        return cmd_encode(flags);
    }
    if (cmd == "eval") {
        return cmd_eval(flags);
    }
    if (cmd == "rescore") {
        return cmd_rescore(flags);
    }
    std::cerr << "Unknown subcommand: " << cmd << "\n";
    return 2;
}
