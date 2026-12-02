// Program start: command line parsing and main().
#include "installer_gui.h"
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <sstream>
#include <sys/stat.h>
#include <unistd.h>
#include <cstring>

// Parses the command line; returns false on an unknown or incomplete option.
bool parse_command_line(int argc, char** argv, CommandLineOptions& options) {
    for (int i = 1; i < argc; i++) {
        std::string argument = argv[i];
        bool hasValue = i + 1 < argc;
        if (argument == "--version") options.printVersion = true;
        else if (argument == "--check") options.checkOnly = true;
        else if (argument == "--install") options.autoInstall = true;
        else if (argument == "--help" || argument == "-h") options.showHelp = true;
        else if (argument == "--self-test" && hasValue) options.selfTestImagePath = argv[++i];
        else if (argument == "--installer" && hasValue) options.installerPath = argv[++i];
        else if (argument == "--prefix" && hasValue) options.prefixPath = argv[++i];
        else if (!argument.empty() && argument[0] != '-') options.installerPath = argument;
        else return false;
    }
    return true;
}

// Entry point: command line, host check, window, event loop (or --check / --self-test / --version).
int main(int argc, char** argv) {
    CommandLineOptions options;
    if (!parse_command_line(argc, argv, options) || options.showHelp) {
        std::printf("Usage: revit-wine-installer [--prefix DIR] [--installer FILE | FILE] [--install] [--check] [--self-test IMAGE.ppm] [--version]\n");
        return options.showHelp ? 0 : 2;
    }
    if (options.printVersion) { std::printf("revit-wine-installer %s\n", kApplicationVersion); return 0; }

    GuiState state;
    state.backendDirectory = find_backend_directory();
    state.prefixPath = options.prefixPath.empty() ? expand_home_directory("~/.autodesk") : expand_home_directory(options.prefixPath);
    state.installerPath = options.installerPath.empty() ? find_installer_executable() : expand_home_directory(options.installerPath);

    // Debug log, always on: ~/.local/state/revit-wine-installer/gui-<timestamp>.log
    const char* stateHome = std::getenv("XDG_STATE_HOME");
    std::string logDirectory = stateHome ? std::string(stateHome) : expand_home_directory("~/.local/state");
    mkdir(logDirectory.c_str(), 0755);
    logDirectory += "/revit-wine-installer";
    mkdir(logDirectory.c_str(), 0755);
    char timestamp[32];
    time_t now = std::time(nullptr);
    std::strftime(timestamp, sizeof(timestamp), "%Y%m%d-%H%M%S", std::localtime(&now));
    state.debugLogPath = logDirectory + "/gui-" + timestamp + ".log";
    write_debug_log(state, std::string("revit-wine-installer ") + kApplicationVersion + " starting");
    write_debug_log(state, "installer: " + state.installerPath);

    std::string report = check_host_requirements(state);
    if (options.checkOnly) { std::fputs(report.c_str(), stdout); return state.missingHostRequirements.empty() ? 0 : 1; }

    if (!open_window(state)) {
        // Fallback without a display: tell the user how to run the backend directly.
        std::fprintf(stderr, "revit-wine-installer: cannot open the X display (is DISPLAY set? XWayland running?).\n"
                             "Run the installer from a terminal instead:\n  bash %s/install.sh --prefix %s %s\n",
                     state.backendDirectory.c_str(), state.prefixPath.c_str(), state.installerPath.c_str());
        return 2;
    }
    std::istringstream lines(report);
    std::string line;
    while (std::getline(lines, line)) append_log_line(state, line);
    state.statusText = state.missingHostRequirements.empty()
        ? (state.installerPath.empty() ? "Enter the path of the Autodesk Revit installer .exe." : "Ready. Press Install.")
        : "Missing host programs: see the log.";
    if (state.installerPath.empty()) state.focusedWidget = WidgetId::InstallerField;

    if (!options.selfTestImagePath.empty()) {
        // Let the window map, render one frame, save it, quit.
        for (int i = 0; i < 20; i++) {
            while (XPending(state.display)) { XEvent event; XNextEvent(state.display, &event); handle_event(state, event); }
            usleep(50000);
        }
        draw_frame(state);
        bool saved = save_back_buffer_ppm(state, options.selfTestImagePath);
        std::printf("self-test: %s %s\n", saved ? "saved" : "FAILED", options.selfTestImagePath.c_str());
        XCloseDisplay(state.display);
        return saved ? 0 : 1;
    }
    install_signal_handlers(state);
    if (options.autoInstall && state.missingHostRequirements.empty()) { start_backend(state); draw_frame(state); }
    run_event_loop(state);
    if (state.backendRunning) stop_backend(state);
    XCloseDisplay(state.display);
    return 0;
}
