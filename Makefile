# Build arxscope (CLI) and arxscope_ui (GUI). V3 only; see README "Build and test".
#   make           CLI + GUI
#   make cli       bin/arxscope
#   make ui        bin/arxscope_ui (needs v-imgui as ~/.vmodules/imgui, README)
#   make test      unit tests
#   make clean

V ?= v
# -nocache: V3's module cache emits a builtin module cc cannot compile
VFLAGS ?= -nocache
export V_MACOS_V3_NO_FALLBACK = 1

SRCS := $(shell find arxml arxmodel flatxml cmd -name '*.v' 2>/dev/null) v.mod

.PHONY: all cli ui test clean
all: cli ui

cli: bin/arxscope
ui: bin/arxscope_ui

bin/arxscope: $(SRCS)
	@mkdir -p $(@D)
	$(V) $(VFLAGS) -prod -o $@ cmd/arxscope

# gcc: V's bundled tcc cannot link the C++ runtime imgui needs
bin/arxscope_ui: $(SRCS)
	@mkdir -p $(@D)
	$(V) $(VFLAGS) -prod -cc gcc -o $@ cmd/arxscope_ui

test:
	$(V) $(VFLAGS) test .

clean:
	rm -rf bin arxscope .arxscope.v3cc.*
