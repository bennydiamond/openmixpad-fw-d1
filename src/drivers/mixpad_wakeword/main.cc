// mixpad_wakeword: standalone C++ microWakeWord runner (TFLite Micro + microfrontend).
// Reads 16 kHz mono S16_LE PCM from stdin (or --wav <file.wav>) and emits JSON
// detection lines on stdout: {"wake":"okay_nabu","score":0.99}

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

#include "frontend.h"
#include "frontend_util.h"

#include "tensorflow/lite/micro/micro_interpreter.h"
#include "tensorflow/lite/micro/micro_mutable_op_resolver.h"
#include "tensorflow/lite/micro/micro_resource_variable.h"
#include "tensorflow/lite/micro/schema/schema_generated.h"

namespace {

constexpr int kSampleRate = 16000;
constexpr int kFeatureSize = 40;
constexpr int kFeatureDurationMs = 30;
constexpr int kFeatureStepMs = 10;
// The silence the model is given after a detection. Measured: 1.71 s leaves nothing of earlier audio in okay_nabu's state.
constexpr int kFlushMs = 2000;
constexpr int kStepSamples = (kSampleRate * kFeatureStepMs) / 1000; // 160
constexpr size_t kTensorArenaSize = 64 * 1024;
constexpr size_t kVarArenaSize = 8 * 1024;

bool read_file_bytes(const std::string &path, std::vector<uint8_t> &out) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) return false;
  auto sz = f.tellg();
  if (sz <= 0) return false;
  out.resize(static_cast<size_t>(sz));
  f.seekg(0);
  return static_cast<bool>(f.read(reinterpret_cast<char *>(out.data()), sz));
}

bool init_frontend(FrontendState *state) {
  FrontendConfig cfg;
  FrontendFillConfigWithDefaults(&cfg);
  cfg.window.size_ms = kFeatureDurationMs;
  cfg.window.step_size_ms = kFeatureStepMs;
  cfg.filterbank.num_channels = kFeatureSize;
  cfg.filterbank.lower_band_limit = 125.0f;
  cfg.filterbank.upper_band_limit = 7500.0f;
  cfg.noise_reduction.smoothing_bits = 10;
  cfg.noise_reduction.even_smoothing = 0.025f;
  cfg.noise_reduction.odd_smoothing = 0.06f;
  cfg.noise_reduction.min_signal_remaining = 0.05f;
  cfg.pcan_gain_control.enable_pcan = 1;
  cfg.pcan_gain_control.strength = 0.95f;
  cfg.pcan_gain_control.offset = 80.0f;
  cfg.pcan_gain_control.gain_bits = 21;
  cfg.log_scale.enable_log = 1;
  cfg.log_scale.scale_shift = 6;
  return FrontendPopulateState(&cfg, state, kSampleRate) != 0;
}

} // namespace

int main(int argc, char **argv) {
  std::string model_path;
  std::string wake_name = "okay_nabu";
  std::string wav_path;
  float threshold = 0.97f;
  int window_size = 5;
  int cooldown_ms = 300;

  for (int i = 1; i < argc; i++) {
    std::string arg = argv[i];
    if (arg == "--model" && i + 1 < argc) {
      model_path = argv[++i];
    } else if (arg == "--name" && i + 1 < argc) {
      wake_name = argv[++i];
    } else if (arg == "--wav" && i + 1 < argc) {
      wav_path = argv[++i];
    } else if (arg == "--threshold" && i + 1 < argc) {
      threshold = std::strtof(argv[++i], nullptr);
    } else if (arg == "--window" && i + 1 < argc) {
      window_size = std::atoi(argv[++i]);
    } else if (arg == "--cooldown-ms" && i + 1 < argc) {
      cooldown_ms = std::atoi(argv[++i]);
    }
  }
  if (model_path.empty()) {
    std::fprintf(stderr, "usage: %s --model <model.tflite> [--name okay_nabu] [--threshold 0.97] [--wav file.wav]\n", argv[0]);
    return 2;
  }
  if (window_size < 1) window_size = 1;
  if (window_size > 32) window_size = 32;

  std::vector<uint8_t> model_bytes;
  if (!read_file_bytes(model_path, model_bytes)) {
    std::fprintf(stderr, "failed to read model: %s\n", model_path.c_str());
    return 1;
  }
  const tflite::Model *model = tflite::GetModel(model_bytes.data());
  if (model->version() != TFLITE_SCHEMA_VERSION) {
    std::fprintf(stderr, "unsupported tflite schema version: %u\n", model->version());
    return 1;
  }

  tflite::MicroMutableOpResolver<24> resolver;
  resolver.AddCallOnce();
  resolver.AddVarHandle();
  resolver.AddReadVariable();
  resolver.AddAssignVariable();
  resolver.AddConv2D();
  resolver.AddDepthwiseConv2D();
  resolver.AddFullyConnected();
  resolver.AddReshape();
  resolver.AddQuantize();
  resolver.AddDequantize();
  resolver.AddStridedSlice();
  resolver.AddConcatenation();
  resolver.AddSplitV();
  resolver.AddLogistic();
  resolver.AddAdd();
  resolver.AddMul();
  resolver.AddMean();
  resolver.AddPack();
  resolver.AddShape();
  resolver.AddExpandDims();
  resolver.AddSlice();

  alignas(16) static uint8_t var_arena[kVarArenaSize];
  alignas(16) static uint8_t tensor_arena[kTensorArenaSize];
  tflite::MicroAllocator *ma = tflite::MicroAllocator::Create(var_arena, kVarArenaSize);
  tflite::MicroResourceVariables *mrv = tflite::MicroResourceVariables::Create(ma, 20);

  tflite::MicroInterpreter interpreter(model, resolver, tensor_arena, kTensorArenaSize, mrv);
  if (interpreter.AllocateTensors() != kTfLiteOk) {
    std::fprintf(stderr, "AllocateTensors failed\n");
    return 1;
  }
  TfLiteTensor *input = interpreter.input(0);
  if (!input || input->dims->size != 3 || input->dims->data[0] != 1 || input->dims->data[2] != kFeatureSize) {
    std::fprintf(stderr, "unexpected model input shape\n");
    return 1;
  }
  const int stride = input->dims->data[1];

  FrontendState frontend;
  if (!init_frontend(&frontend)) {
    std::fprintf(stderr, "FrontendPopulateState failed\n");
    return 1;
  }

  FILE *in = stdin;
  if (!wav_path.empty()) {
    in = std::fopen(wav_path.c_str(), "rb");
    if (!in) {
      std::fprintf(stderr, "failed to open wav: %s\n", wav_path.c_str());
      FrontendFreeStateContents(&frontend);
      return 1;
    }
    uint8_t hdr[44];
    if (std::fread(hdr, 1, 44, in) == 44 && std::memcmp(hdr, "RIFF", 4) != 0) {
      std::fseek(in, 0, SEEK_SET);
    }
  }

  std::vector<int16_t> pcm_buf;
  pcm_buf.reserve(4096);
  int16_t read_chunk[kStepSamples];
  int stride_step = 0;
  std::vector<uint8_t> recent(static_cast<size_t>(window_size), 0);
  int recent_idx = 0;
  int cooldown_steps = 0;
  const int invoke_ms = kFeatureStepMs * stride;
  const int cooldown_limit = cooldown_ms / invoke_ms;

  while (true) {
    size_t n = std::fread(read_chunk, sizeof(int16_t), kStepSamples, in);
    if (n == 0) break;
    pcm_buf.insert(pcm_buf.end(), read_chunk, read_chunk + n);

    while (!pcm_buf.empty()) {
      size_t num_read = 0;
      FrontendOutput out = FrontendProcessSamples(&frontend, pcm_buf.data(), pcm_buf.size(), &num_read);
      if (num_read > 0) {
        pcm_buf.erase(pcm_buf.begin(), pcm_buf.begin() + static_cast<std::ptrdiff_t>(num_read));
      }
      if (out.size == 0) {
        if (num_read == 0) break;
        continue;
      }

      int8_t features[kFeatureSize];
      for (int i = 0; i < kFeatureSize; i++) {
        int32_t v = (static_cast<int32_t>(out.values[i]) * 256 + 333) / 666 - 128;
        if (v < -128) v = -128;
        if (v > 127) v = 127;
        features[i] = static_cast<int8_t>(v);
      }

      std::memcpy(tflite::GetTensorData<int8_t>(input) + kFeatureSize * stride_step, features, kFeatureSize);
      stride_step++;
      if (stride_step < stride) continue;
      stride_step = 0;

      if (interpreter.Invoke() != kTfLiteOk) {
        std::fprintf(stderr, "Invoke failed\n");
        break;
      }
      TfLiteTensor *output = interpreter.output(0);
      uint8_t prob_u8 = output->data.uint8[0];
      recent[static_cast<size_t>(recent_idx)] = prob_u8;
      recent_idx = (recent_idx + 1) % window_size;

      if (cooldown_steps > 0) {
        cooldown_steps--;
        continue;
      }

      uint32_t sum = 0;
      for (uint8_t p : recent) sum += p;
      float avg = static_cast<float>(sum) / (255.0f * static_cast<float>(window_size));
      if (avg >= threshold) {
        std::printf("{\"wake\":\"%s\",\"score\":%.3f}\n", wake_name.c_str(), avg);
        std::fflush(stdout);
        std::fill(recent.begin(), recent.end(), 0);
        cooldown_steps = cooldown_limit;
        // The caller stops sending audio during a voice session, so the model would still hold this phrase when
        // the audio comes back, and could report it again.
        for (int ms = 0; ms < kFlushMs; ms += invoke_ms) {
          std::memset(tflite::GetTensorData<int8_t>(input), -128, static_cast<size_t>(kFeatureSize * stride));
          if (interpreter.Invoke() != kTfLiteOk) break;
        }
      }
    }
  }

  if (!wav_path.empty() && in) std::fclose(in);
  FrontendFreeStateContents(&frontend);
  return 0;
}
