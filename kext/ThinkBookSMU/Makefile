SDK := $(shell xcrun --sdk macosx --show-sdk-path)
KERNEL := $(SDK)/System/Library/Frameworks/Kernel.framework/Headers
ABI := ../../Sources/CThinkBookABI/include
OUT := build/ThinkBookSMU.kext
BIN := $(OUT)/Contents/MacOS/ThinkBookSMU

TARGET := -arch x86_64 -mmacosx-version-min=12.0 -isysroot "$(SDK)"
CFLAGS := $(TARGET) -isystem "$(KERNEL)" -I"$(ABI)" -mkernel -fno-builtin -fno-common \
          -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT -O2 -Wall -Wextra
CXXFLAGS := $(CFLAGS) -std=gnu++17 -fno-rtti -fno-exceptions -fapple-kext
LDFLAGS := $(TARGET) -nostdlib -Xlinker -kext -Xlinker -export_dynamic -lkmod -lkmodc++ -lcc_kext

.PHONY: all clean
.DELETE_ON_ERROR:

all: $(BIN)

build/ThinkBookSMU.o: ThinkBookSMU.cpp nmsmn_policy.h $(ABI)/thinkbook_smu_abi.h Makefile
	mkdir -p build
	xcrun clang++ $(CXXFLAGS) -c $< -o $@

build/kmod_info.o: kmod_info.c Makefile
	mkdir -p build
	xcrun clang $(CFLAGS) -c $< -o $@

$(BIN): build/ThinkBookSMU.o build/kmod_info.o Info.plist Makefile
	mkdir -p $(OUT)/Contents/MacOS
	cp Info.plist $(OUT)/Contents/Info.plist
	xcrun clang++ $(LDFLAGS) build/ThinkBookSMU.o build/kmod_info.o -o $@
	codesign -f -s - $(OUT)
	@echo "Built $(OUT)"

clean:
	rm -rf build
