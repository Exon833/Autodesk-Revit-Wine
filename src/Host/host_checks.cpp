// The host: required programs, disk space, finding the installer, the backend and an installed Revit.
#include "installer_gui.h"
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <glob.h>
#include <sstream>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

// Checks the tools and disk space the backend needs; fills missingHostRequirements and returns a report.
std::string check_host_requirements(GuiState& state) {
    state.missingHostRequirements.clear();
    std::string report;
    report += "backend: " + (state.backendDirectory.empty() ? std::string("NOT FOUND") : state.backendDirectory) + "\n";
    if (state.backendDirectory.empty()) state.missingHostRequirements.push_back("backend scripts (install.sh)");
    // The Wine shipped with the installer (same candidates as install.sh) is required; the host's Wine is not used.
    // It counts only if it starts here: a system with an older C library than the build's cannot run it.
    bool bundledWineStarts = false;
    for (const char* candidate : {"/../wine/bin/wine", "/../build/portable/wine-runtime/bin/wine", "/../build/wine-runtime/bin/wine"}) {
        std::string candidatePath = state.backendDirectory + candidate;
        if (state.backendDirectory.empty() || access(candidatePath.c_str(), X_OK) != 0) continue;
        char version[128] = "";
        FILE* pipe = popen(("'" + candidatePath + "' --version 2>/dev/null").c_str(), "r");
        bool printedItsVersion = pipe && fgets(version, sizeof(version), pipe);
        bundledWineStarts = pipe && pclose(pipe) == 0 && printedItsVersion;
        if (bundledWineStarts) {
            report += "wine: " + candidatePath + "  (bundled)\nwine version: " + version;
            break;
        }
        report += "bundled Wine does not start on this system (its C library is most likely older than the build's; the portable build needs glibc 2.35 or newer): " + candidatePath + "\n";
    }
    if (!bundledWineStarts) {
        state.missingHostRequirements.push_back("bundled Wine");
        report += "MISSING: bundled Wine  (the AppImage contains it; in the source tree build it with backend/portablebuild/build.sh, or with backend/winebuild/build.sh on a current distribution)\n";
    }
    for (const char* tool : {"winetricks", "bsdtar", "cabextract", "curl", "python3"}) {
        std::string path = find_executable_in_path(tool);
        if (path.empty()) {
            state.missingHostRequirements.push_back(tool);
            report += std::string("MISSING: ") + tool + "  (Arch: pacman -S winetricks libarchive cabextract curl python; Debian/Ubuntu: apt install winetricks libarchive-tools cabextract curl python3)\n";
        } else {
            report += std::string(tool) + ": " + path + "\n";
        }
    }
    report += std::string("gcc: ") + (find_executable_in_path("gcc").empty() ? "not found (prebuilt shims will be used)" : "found") + "\n";
    // Free space at the prefix or its nearest existing parent folder.
    std::string probe = state.prefixPath.empty() ? std::string("/") : state.prefixPath;
    while (!probe.empty() && access(probe.c_str(), F_OK) != 0) {
        size_t slash = probe.rfind('/');
        probe = slash == std::string::npos ? "/" : probe.substr(0, slash == 0 ? 1 : slash);
    }
    struct statvfs space{};
    if (statvfs(probe.c_str(), &space) == 0) {
        double freeGigabytes = (double)space.f_bavail * space.f_frsize / (1024.0 * 1024 * 1024);
        char line[160];
        std::snprintf(line, sizeof(line), "free disk at %s: %.0f GB%s\n", probe.c_str(), freeGigabytes,
                      freeGigabytes < 60 ? "  (WARNING: a full install needs about 60 GB)" : "");
        report += line;
    }
    state.revitInstalled = is_revit_installed(state.prefixPath);
    report += std::string("Revit installed in prefix: ") + (state.revitInstalled ? "yes" : "no") + "\n";
    report += state.missingHostRequirements.empty() ? "host check: OK\n" : "host check: FAILED (install the missing programs first)\n";
    return report;
}

// Runs the host check and writes its report into the on-screen log.
void run_host_check(GuiState& state) {
    std::istringstream lines(check_host_requirements(state));
    std::string line;
    while (std::getline(lines, line)) append_log_line(state, line);
    state.statusText = state.missingHostRequirements.empty() ? "Host check OK. Ready to install." : "Host check failed: see the log.";
}

// True when the prefix holds a Revit.exe and the launcher script.
bool is_revit_installed(const std::string& prefixPath) {
    glob_t matches{};
    std::string pattern = prefixPath + "/drive_c/Program Files/Autodesk/Revit 20*/Revit.exe";
    bool found = glob(pattern.c_str(), 0, nullptr, &matches) == 0 && matches.gl_pathc > 0;
    globfree(&matches);
    return found && access((prefixPath + "/launcher/revit.sh").c_str(), X_OK) == 0;
}

// Returns the full path of a program found in $PATH, or "" when missing.
std::string find_executable_in_path(const std::string& name) {
    const char* pathVariable = std::getenv("PATH");
    std::istringstream directories(pathVariable ? pathVariable : "/usr/bin:/bin");
    std::string directory;
    while (std::getline(directories, directory, ':')) {
        if (directory.empty()) continue;
        std::string candidate = directory + "/" + name;
        if (access(candidate.c_str(), X_OK) == 0) return candidate;
    }
    return "";
}

// Finds the newest Autodesk Revit setup .exe next to the program, in the start folder, or in the usual download folders.
std::string find_installer_executable() {
    std::vector<std::string> directories;
    if (const char* ownerWorkingDirectory = std::getenv("OWD")) directories.push_back(ownerWorkingDirectory);
    char currentDirectory[PATH_MAX];
    if (getcwd(currentDirectory, sizeof(currentDirectory))) directories.push_back(currentDirectory);
    char executablePath[PATH_MAX];
    ssize_t length = readlink("/proc/self/exe", executablePath, sizeof(executablePath) - 1);
    if (length > 0) {
        std::string executableDirectory(executablePath, (size_t)length);
        executableDirectory = executableDirectory.substr(0, executableDirectory.rfind('/'));
        directories.push_back(executableDirectory);
        directories.push_back(executableDirectory + "/..");
        directories.push_back(executableDirectory + "/../..");
    }
    if (const char* home = std::getenv("HOME")) {
        directories.push_back(std::string(home) + "/Downloads");
        directories.push_back(std::string(home) + "/Desktop");
        directories.push_back(std::string(home) + "/Desktop/Autodesk");
    }
    std::string newestPath;
    time_t newestTime = 0;
    for (const std::string& directory : directories) {
        glob_t matches{};
        std::string pattern = directory + "/Autodesk_Revit*setup*.exe";
        if (glob(pattern.c_str(), 0, nullptr, &matches) == 0) {
            for (size_t i = 0; i < matches.gl_pathc; i++) {
                struct stat info{};
                if (stat(matches.gl_pathv[i], &info) == 0 && info.st_mtime > newestTime) {
                    newestTime = info.st_mtime;
                    char resolved[PATH_MAX];
                    newestPath = realpath(matches.gl_pathv[i], resolved) ? resolved : matches.gl_pathv[i];
                }
            }
        }
        globfree(&matches);
    }
    return newestPath;
}

// Locates the backend scripts folder (AppImage, installed, or source tree layout).
std::string find_backend_directory() {
    std::vector<std::string> candidates;
    if (const char* appDirectory = std::getenv("APPDIR"))
        candidates.push_back(std::string(appDirectory) + "/usr/share/revit-wine-installer/backend");
    char executablePath[PATH_MAX];
    ssize_t length = readlink("/proc/self/exe", executablePath, sizeof(executablePath) - 1);
    if (length > 0) {
        std::string executableDirectory(executablePath, (size_t)length);
        executableDirectory = executableDirectory.substr(0, executableDirectory.rfind('/'));
        candidates.push_back(executableDirectory + "/../share/revit-wine-installer/backend");
        candidates.push_back(executableDirectory + "/../backend");
        candidates.push_back(executableDirectory + "/backend");
    }
    candidates.push_back("backend");
    for (const std::string& candidate : candidates) {
        char resolved[PATH_MAX];
        if (realpath((candidate + "/install.sh").c_str(), resolved)) {
            std::string script(resolved);
            return script.substr(0, script.rfind('/'));
        }
    }
    return "";
}

// Replaces a leading "~" with $HOME.
std::string expand_home_directory(const std::string& path) {
    const char* home = std::getenv("HOME");
    if (!home || path.empty() || path[0] != '~') return path;
    return std::string(home) + path.substr(1);
}
