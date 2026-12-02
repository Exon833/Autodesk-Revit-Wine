// The backend process (install.sh): starting, reading its output, finishing, cancelling, and launching Revit.
#include "installer_gui.h"
#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <sys/wait.h>
#include <unistd.h>

// Validates the inputs and starts backend/install.sh in its own process group with its output piped to us.
bool start_backend(GuiState& state) {
    if (state.backendRunning) return false;
    state.installerPath = expand_home_directory(state.installerPath);
    state.prefixPath = expand_home_directory(state.prefixPath);
    if (access(state.installerPath.c_str(), R_OK) != 0) { state.statusText = "Installer file not found: " + state.installerPath; return false; }
    if (state.prefixPath.empty() || state.prefixPath[0] != '/') { state.statusText = "The prefix must be an absolute path."; return false; }
    if (state.prefixPath.find_first_of(" \t:") != std::string::npos) { state.statusText = "The prefix path must not contain spaces or colons."; return false; }
    std::string script = state.backendDirectory + "/install.sh";
    if (access(script.c_str(), R_OK) != 0) { state.statusText = "Backend install.sh not found in " + state.backendDirectory; return false; }

    std::vector<std::string> arguments = {"bash", script, "--prefix", state.prefixPath};
    if (!state.addDesktopEntry) arguments.push_back("--no-desktop");
    if (!state.cleanCacheAfterwards) arguments.push_back("--keep-cache");
    if (state.installSucceeded || is_revit_installed(state.prefixPath)) arguments.push_back("--reinstall");
    arguments.push_back(state.installerPath);

    int pipeFds[2];
    if (pipe(pipeFds) != 0) { state.statusText = "pipe() failed."; return false; }
    pid_t pid = fork();
    if (pid < 0) { state.statusText = "fork() failed."; close(pipeFds[0]); close(pipeFds[1]); return false; }
    if (pid == 0) {
        setsid();   // own process group: Cancel kills the whole install tree
        int devNull = open("/dev/null", O_RDONLY);
        if (devNull >= 0) dup2(devNull, 0);
        dup2(pipeFds[1], 1);
        dup2(pipeFds[1], 2);
        close(pipeFds[0]); close(pipeFds[1]);
        unsetenv("WINEPREFIX");
        std::vector<char*> argv;
        for (std::string& argument : arguments) argv.push_back(argument.data());
        argv.push_back(nullptr);
        execvp("bash", argv.data());
        _exit(127);
    }
    close(pipeFds[1]);
    fcntl(pipeFds[0], F_SETFL, O_NONBLOCK);
    state.backendPid = pid;
    state.backendOutputFd = pipeFds[0];
    state.backendRunning = true;
    state.backendCancelled = false;
    state.installFinished = false;
    state.installSucceeded = false;
    state.sawDoneLine = false;
    state.closeConfirmPending = false;
    state.currentStep = 0;
    state.logScrollOffset = 0;
    state.statusText = "Starting the installer...";
    std::string commandLine = "+";
    for (const std::string& argument : arguments) commandLine += " " + argument;
    append_log_line(state, commandLine);
    return true;
}

// Reads whatever the backend has written, splits it into log lines and tracks the step and status.
void read_backend_output(GuiState& state) {
    char buffer[4096];
    ssize_t count;
    while ((count = read(state.backendOutputFd, buffer, sizeof(buffer))) > 0) {
        state.partialOutputLine.append(buffer, (size_t)count);
        size_t newline;
        while ((newline = state.partialOutputLine.find('\n')) != std::string::npos) {
            std::string line = state.partialOutputLine.substr(0, newline);
            state.partialOutputLine.erase(0, newline + 1);
            if (!line.empty() && line.back() == '\r') line.pop_back();
            append_log_line(state, line);
            int step = 0, total = 0;
            if (std::sscanf(line.c_str(), "==> %d/%d", &step, &total) == 2) { state.currentStep = step; state.statusText = line.substr(4); }
            else if (line.rfind("Done:", 0) == 0) { state.sawDoneLine = true; state.statusText = line; }
            else if (line.rfind("ERROR:", 0) == 0 || line.rfind("WARNING:", 0) == 0) state.statusText = line;
            else if (line.rfind("  ", 0) == 0 && line.size() > 2) state.statusText = line.substr(2);
        }
    }
    if (count == 0) {
        int waitStatus = 0;
        waitpid(state.backendPid, &waitStatus, 0);
        finish_backend(state, waitStatus);
    }
    // count < 0 with EAGAIN: nothing more for now.
}

// Fail-safe: notices a backend that exited while something else still holds the pipe open. Returns true when it finished.
bool poll_backend_exit(GuiState& state) {
    if (!state.backendRunning) return false;
    int waitStatus = 0;
    if (waitpid(state.backendPid, &waitStatus, WNOHANG) != state.backendPid) return false;
    char buffer[4096];
    ssize_t count;
    while ((count = read(state.backendOutputFd, buffer, sizeof(buffer))) > 0) state.partialOutputLine.append(buffer, (size_t)count);
    finish_backend(state, waitStatus);
    return true;
}

// Records the backend's exit, closes the pipe and sets the final status.
void finish_backend(GuiState& state, int waitStatus) {
    if (state.backendOutputFd >= 0) { close(state.backendOutputFd); state.backendOutputFd = -1; }
    if (!state.partialOutputLine.empty()) { append_log_line(state, state.partialOutputLine); state.partialOutputLine.clear(); }
    state.backendExitCode = WIFEXITED(waitStatus) ? WEXITSTATUS(waitStatus) : 128 + (WIFSIGNALED(waitStatus) ? WTERMSIG(waitStatus) : 0);
    state.backendRunning = false;
    state.backendPid = 0;
    state.installFinished = true;
    state.installSucceeded = state.backendExitCode == 0 && state.sawDoneLine;
    state.revitInstalled = is_revit_installed(state.prefixPath);
    if (state.installSucceeded) {
        state.currentStep = kTotalInstallSteps;
        state.statusText = "Installation finished. Use Launch Revit; sign in with your Autodesk account on first start.";
    } else if (state.backendCancelled) {
        state.statusText = "Installation cancelled. Press Install to resume (finished steps are skipped).";
    } else {
        char text[200];
        std::snprintf(text, sizeof(text), "Installation failed (exit %d). See the log above and %s/install-logs/.", state.backendExitCode, state.prefixPath.c_str());
        state.statusText = text;
    }
    append_log_line(state, state.statusText);
}

// Cancels a running install: terminates the backend's process group and ends the prefix's Wine session.
void stop_backend(GuiState& state) {
    if (!state.backendRunning) return;
    state.backendCancelled = true;
    state.statusText = "Cancelling: stopping the installer and the Wine session...";
    append_log_line(state, "Cancel requested by the user");
    kill(-state.backendPid, SIGTERM);
    pid_t pid = fork();
    if (pid == 0) {
        setenv("WINEPREFIX", state.prefixPath.c_str(), 1);
        execl((state.prefixPath + "/wine/bin/wineserver").c_str(), "wineserver", "-k", (char*)nullptr);   // the prefix's bundled Wine
        _exit(127);
    }
    if (pid > 0) waitpid(pid, nullptr, 0);
}

// Makes SIGTERM/SIGINT/SIGHUP end the event loop cleanly, so a running install is cancelled instead of orphaned.
void install_signal_handlers(GuiState& state) {
    static GuiState* signalledState = nullptr;
    signalledState = &state;
    struct sigaction action{};
    action.sa_handler = [](int) { if (signalledState) signalledState->quitRequested = true; };
    sigemptyset(&action.sa_mask);
    action.sa_flags = 0;   // no SA_RESTART: select() returns EINTR and the loop sees quitRequested
    sigaction(SIGTERM, &action, nullptr);
    sigaction(SIGINT, &action, nullptr);
    sigaction(SIGHUP, &action, nullptr);
}

// Starts Revit through the prefix's launcher script, detached, with its output logged in the prefix.
bool launch_revit(GuiState& state) {
    std::string launcher = state.prefixPath + "/launcher/revit.sh";
    if (access(launcher.c_str(), X_OK) != 0) { state.statusText = "Launcher not found: " + launcher; return false; }
    pid_t pid = fork();
    if (pid < 0) return false;
    if (pid == 0) {
        setsid();
        std::string logPath = state.prefixPath + "/install-logs/revit-launch.log";
        int logFd = open(logPath.c_str(), O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (logFd >= 0) { dup2(logFd, 1); dup2(logFd, 2); }
        int devNull = open("/dev/null", O_RDONLY);
        if (devNull >= 0) dup2(devNull, 0);
        execl(launcher.c_str(), launcher.c_str(), (char*)nullptr);
        _exit(127);
    }
    state.statusText = "Revit is starting (first start takes a while; sign in with your Autodesk account).";
    append_log_line(state, "+ " + launcher + "  (output: " + state.prefixPath + "/install-logs/revit-launch.log)");
    return true;
}
