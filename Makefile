# Builds the Revit Wine Installer GUI (Xlib + Xft only; no extra dependencies).
MAKEFLAGS += -j$(shell nproc)
CXX ?= g++
CXXFLAGS ?= -std=c++17 -O2 -g -Wall -Wextra -Isrc $(shell pkg-config --cflags x11 xft)
LDLIBS := $(shell pkg-config --libs x11 xft)
# src/ is split by function: UI/, Installer/, Host/, Logging/ and main.cpp.
SOURCES := $(wildcard src/*.cpp src/*/*.cpp)
OBJECTS := $(SOURCES:src/%.cpp=build/obj/%.o)

build/revit-wine-installer: $(OBJECTS)
	$(CXX) -o $@ $^ $(LDLIBS)

build/obj/%.o: src/%.cpp src/installer_gui.h
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c -o $@ $<

# Test helper that sends clicks, keys and a paste to the GUI (tests/test_gui_events.sh).
build/gui_event_sender: tests/gui_event_sender.cpp
	$(CXX) $(CXXFLAGS) -o $@ $< $(shell pkg-config --libs x11)

test: build/revit-wine-installer build/gui_event_sender
	tests/test_backend.sh && tests/test_gui.sh && tests/test_gui_events.sh

clean:
	rm -rf build/obj build/revit-wine-installer build/gui_event_sender build/*.ppm

.PHONY: test clean
