CC       := clang
CXX      := clang++
ARCH     := -arch arm64 -mmacosx-version-min=14.0

OBS_APP      := /Applications/OBS.app
OBS_FW       := $(OBS_APP)/Contents/Frameworks
OBS_SDK      := vendor/obs-studio
RNNOISE_DIR  := $(OBS_SDK)/plugins/obs-filters/rnnoise

INCLUDES := \
	-Isrc/include \
	-I$(OBS_SDK)/libobs \
	-I$(OBS_SDK)/frontend/api \
	-I$(RNNOISE_DIR)/include \
	-I$(RNNOISE_DIR)/src \
	-I/opt/homebrew/include \
	-I/usr/local/include

RNNOISE_SRCS := \
	$(RNNOISE_DIR)/src/celt_lpc.c \
	$(RNNOISE_DIR)/src/denoise.c \
	$(RNNOISE_DIR)/src/kiss_fft.c \
	$(RNNOISE_DIR)/src/pitch.c \
	$(RNNOISE_DIR)/src/rnn.c \
	$(RNNOISE_DIR)/src/rnn_data.c \
	$(RNNOISE_DIR)/src/rnn_reader.c

CFLAGS    := $(ARCH) -O2 -fPIC -Wall -Wextra -Wno-unused-parameter $(INCLUDES)
OBJCFLAGS := $(ARCH) -O2 -fPIC -fobjc-arc -Wall -Wextra -Wno-unused-parameter $(INCLUDES)

FRAMEWORKS_DSP := \
	-framework AudioToolbox \
	-framework AudioUnit \
	-framework Accelerate \
	-framework CoreFoundation

LDFLAGS := $(ARCH) -bundle \
	-F$(OBS_FW) \
	-framework libobs \
	$(OBS_FW)/obs-frontend-api.dylib \
	-framework Cocoa \
	-framework AppKit \
	-framework Foundation \
	$(FRAMEWORKS_DSP) \
	-Wl,-rpath,@executable_path/../Frameworks \
	-Wl,-rpath,$(OBS_FW)

BUILD_DIR   := build
OBJ_DIR     := $(BUILD_DIR)/obj
PLUGIN_NAME := KinFxVoicePro
BUNDLE_DIR  := $(BUILD_DIR)/$(PLUGIN_NAME).plugin
OBS_PLUGINS := $(HOME)/Library/Application Support/obs-studio/plugins

RNNOISE_OBJS := $(patsubst $(RNNOISE_DIR)/src/%.c,$(OBJ_DIR)/rnnoise_%.o,$(RNNOISE_SRCS))

.PHONY: all clean test test-obs install deps

all: $(BUNDLE_DIR)

deps:
	@./scripts/setup_deps.sh

$(OBS_SDK)/libobs/obs-module.h:
	@echo "Missing $(OBS_SDK) headers/RNNoise sources. Run './scripts/setup_deps.sh' or 'make deps' first."
	@exit 1

$(OBJ_DIR):
	@mkdir -p $(OBJ_DIR)

$(OBJ_DIR)/rnnoise_%.o: $(RNNOISE_DIR)/src/%.c | $(OBJ_DIR)
	$(CC) $(ARCH) -O3 -fPIC -DRNNOISE_BUILD -DCOMPILE_OPUS -I$(RNNOISE_DIR)/include -I$(RNNOISE_DIR)/src -c $< -o $@

$(OBJ_DIR)/apple_ai.o: src/apple_ai.mm src/apple_ai.h | $(OBJ_DIR)
	$(CXX) $(OBJCFLAGS) -std=c++17 -c $< -o $@

$(OBJ_DIR)/dsp_engine.o: src/dsp_engine.c src/dsp_engine.h src/apple_ai.h | $(OBJ_DIR)
	$(CC) $(CFLAGS) -std=c11 -c $< -o $@

$(OBJ_DIR)/obs_plugin.o: src/obs_plugin.c src/plugin_bridge.h src/dsp_engine.h | $(OBJ_DIR)
	$(CC) $(CFLAGS) -std=c11 -c $< -o $@

$(OBJ_DIR)/panel_ui.o: src/panel_ui.mm src/plugin_bridge.h src/dsp_engine.h | $(OBJ_DIR)
	$(CXX) $(OBJCFLAGS) -std=c++17 -c $< -o $@

$(BUNDLE_DIR): $(RNNOISE_OBJS) $(OBJ_DIR)/apple_ai.o $(OBJ_DIR)/dsp_engine.o $(OBJ_DIR)/obs_plugin.o $(OBJ_DIR)/panel_ui.o Info.plist
	@rm -rf $(BUNDLE_DIR)
	@mkdir -p $(BUNDLE_DIR)/Contents/MacOS $(BUNDLE_DIR)/Contents/Resources
	cp Info.plist $(BUNDLE_DIR)/Contents/Info.plist
	$(CXX) $(RNNOISE_OBJS) $(OBJ_DIR)/apple_ai.o $(OBJ_DIR)/dsp_engine.o $(OBJ_DIR)/obs_plugin.o $(OBJ_DIR)/panel_ui.o $(LDFLAGS) -o $(BUNDLE_DIR)/Contents/MacOS/$(PLUGIN_NAME)
	codesign --force --sign - $(BUNDLE_DIR)

$(BUILD_DIR)/test_dsp: $(RNNOISE_OBJS) $(OBJ_DIR)/apple_ai.o $(OBJ_DIR)/dsp_engine.o tests/test_dsp.c
	$(CXX) $(CFLAGS) -std=c11 -x c tests/test_dsp.c -x none $(OBJ_DIR)/dsp_engine.o $(OBJ_DIR)/apple_ai.o $(RNNOISE_OBJS) $(FRAMEWORKS_DSP) -lm -o $@

test: $(BUILD_DIR)/test_dsp
	./$(BUILD_DIR)/test_dsp

$(BUILD_DIR)/test_obs: $(RNNOISE_OBJS) $(OBJ_DIR)/apple_ai.o $(OBJ_DIR)/dsp_engine.o $(OBJ_DIR)/panel_ui.o src/obs_plugin.c tests/test_obs.c
	$(CXX) $(CFLAGS) -std=c11 -x c tests/test_obs.c -x none $(filter %.o,$^) $(filter-out -bundle,$(LDFLAGS)) -o $@

test-obs: $(BUILD_DIR)/test_obs
	./$(BUILD_DIR)/test_obs

install: all
	@mkdir -p "$(OBS_PLUGINS)"
	@rm -rf "$(OBS_PLUGINS)/CantoVoicePro.plugin"
	rsync -a --delete "$(BUNDLE_DIR)/" "$(OBS_PLUGINS)/$(PLUGIN_NAME).plugin/"
	codesign --force --sign - "$(OBS_PLUGINS)/$(PLUGIN_NAME).plugin"
	@echo "Installed -> $(OBS_PLUGINS)/$(PLUGIN_NAME).plugin"

clean:
	rm -rf $(BUILD_DIR)
