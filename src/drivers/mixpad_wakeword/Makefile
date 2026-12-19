# Builds mixpad_wakeword for arm64 (default) or host (TARGET=host for PC testing).

TFLM_DIR := third_party/tflm
MF_DIR   := third_party/microfrontend

TARGET ?= arm64
ifeq ($(TARGET),host)
  CXX      := clang++
  CC       := clang
  OUT      ?= ../../../build/host/mixpad_wakeword
  SYSFLAGS :=
else
  CXX      := aarch64-linux-gnu-g++
  CC       := aarch64-linux-gnu-gcc
  OUT      ?= ../../../build/arm64/mixpad_wakeword
  ROOTFS   ?= ../../../sysroot
  SYSFLAGS := --sysroot=$(ROOTFS)
endif

INCLUDES := -I. \
  -I$(TFLM_DIR) \
  -I$(TFLM_DIR)/third_party/flatbuffers/include \
  -I$(TFLM_DIR)/third_party/gemmlowp \
  -I$(TFLM_DIR)/third_party/ruy \
  -I$(TFLM_DIR)/third_party/kissfft \
  -I$(TFLM_DIR)/third_party/kissfft/tools \
  -I$(MF_DIR)/include \
  -I$(MF_DIR)/src

DEFINES := -DTF_LITE_STATIC_MEMORY -DTF_LITE_DISABLE_X86_NEON -DFLATBUFFERS_LOCALE_INDEPENDENT=0
CXXFLAGS := -O2 -std=c++17 -fno-rtti -fno-exceptions $(SYSFLAGS) $(DEFINES) $(INCLUDES)
CFLAGS   := -O2 $(SYSFLAGS) $(DEFINES) $(INCLUDES)
LDFLAGS  := $(SYSFLAGS) -lm -lpthread

TFLM_SRCS := $(shell find $(TFLM_DIR)/tensorflow/lite $(TFLM_DIR)/signal/micro $(TFLM_DIR)/signal/src -name '*.cc' -o -name '*.c' | grep -v '_test\.cc$$' | grep -v 'test_helper' | grep -v 'mock_micro_graph' | grep -v 'kernel_runner' | grep -v 'detection_postprocess' | grep -v '/hexagon/' | grep -v '/xtensa/')
MF_C_SRCS := $(wildcard $(MF_DIR)/src/*.c)
MF_CC_SRCS := $(wildcard $(MF_DIR)/src/*.cc)
KISS_SRCS :=

OBJ_DIR := ../../../build/obj/mixpad_wakeword/$(TARGET)
OBJS := $(OBJ_DIR)/main.o \
        $(patsubst %.cc,$(OBJ_DIR)/%.o,$(filter %.cc,$(TFLM_SRCS) $(MF_CC_SRCS))) \
        $(patsubst %.c,$(OBJ_DIR)/%.o,$(filter %.c,$(TFLM_SRCS) $(MF_C_SRCS) $(KISS_SRCS)))

all: $(OUT)

$(OUT): $(OBJS)
	@mkdir -p $(dir $@)
	$(CXX) $(OBJS) $(LDFLAGS) -o $@

$(OBJ_DIR)/main.o: main.cc
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@

$(OBJ_DIR)/%.o: %.cc
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@

$(OBJ_DIR)/%.o: %.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -rf $(OBJ_DIR) $(OUT)

.PHONY: all clean
