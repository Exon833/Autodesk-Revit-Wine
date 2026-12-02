// Logging: the debug log file (always on) and the on-screen log.
#include "installer_gui.h"
#include <cstdio>
#include <ctime>

// Appends a timestamped line to the GUI debug log (always on).
void write_debug_log(GuiState& state, const std::string& message) {
    if (state.debugLogPath.empty()) return;
    FILE* file = std::fopen(state.debugLogPath.c_str(), "a");
    if (!file) return;
    char timestamp[32];
    time_t now = std::time(nullptr);
    std::strftime(timestamp, sizeof(timestamp), "%Y-%m-%d %H:%M:%S", std::localtime(&now));
    std::fprintf(file, "%s %s\n", timestamp, message.c_str());
    std::fclose(file);
}

// Appends a line to the on-screen log (capped) and to the debug log file.
void append_log_line(GuiState& state, const std::string& line) {
    state.logLines.push_back(line);
    if (state.logLines.size() > 5000) state.logLines.erase(state.logLines.begin(), state.logLines.begin() + 1000);
    write_debug_log(state, line);
}
