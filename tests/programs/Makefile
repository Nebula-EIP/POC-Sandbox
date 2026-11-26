CXX      ?= g++
CXXFLAGS ?= -std=c++23 -O2 -Wall -Wextra -Werror
BUILD_DIR := ../../build

TARGETS := \
	$(BUILD_DIR)/00_noop \
	$(BUILD_DIR)/00_nebula_valid \
	$(BUILD_DIR)/01_infinite_loop \
	$(BUILD_DIR)/02_fork_bomb \
	$(BUILD_DIR)/03_memory_bomb \
	$(BUILD_DIR)/04_network_access \
	$(BUILD_DIR)/05_fs_escape

.PHONY: all clean

all: $(TARGETS)

$(BUILD_DIR)/%: %.cpp
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) $< -o $@

clean:
	rm -rf $(BUILD_DIR)
