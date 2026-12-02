// Shared state and declarations of the Revit Wine Installer GUI (Xlib + Xft).
// Functions are grouped by what they do: UI/ (window, drawing, input), Installer/ (backend process),
// Host/ (host checks and paths), Logging/ (debug and on-screen log); main.cpp starts the program.
#pragma once
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <X11/Xft/Xft.h>
#include <string>
#include <vector>
#include <sys/types.h>

constexpr const char* kApplicationVersion = "1.0.0";
constexpr const char* kWindowTitle = "Revit 2027 Wine Installer";
constexpr int kTotalInstallSteps = 5;
constexpr int kTitleBarHeight = 36;

enum class WidgetId {
    NoWidget, TitleBar, CloseButton, MinimizeButton, InstallerField, BrowseButton, PrefixField,
    DesktopCheckbox, CleanCacheCheckbox, CheckButton, InstallButton, CancelButton,
    LaunchButton, LogPane, FileBrowserList
};

struct Rect {
    int x = 0, y = 0, width = 0, height = 0;
    bool contains(int pointX, int pointY) const {
        return pointX >= x && pointY >= y && pointX < x + width && pointY < y + height;
    }
};

struct Palette {
    XftColor windowBackground, titleBarBackground, panelBackground, fieldBackground, border,
             text, mutedText, accent, accentHover, accentText, danger, success, progressTrack;
};

struct CommandLineOptions {
    bool printVersion = false;
    bool checkOnly = false;
    bool showHelp = false;
    bool autoInstall = false;
    std::string selfTestImagePath;
    std::string installerPath;
    std::string prefixPath;
};

struct GuiState {
    // X11
    Display* display = nullptr;
    int screen = 0;
    Visual* visual = nullptr;
    Colormap colormap = 0;
    Window window = 0;
    Pixmap backBuffer = 0;
    GC graphicsContext = nullptr;
    XftDraw* xftDraw = nullptr;
    XftFont* uiFont = nullptr;
    XftFont* titleFont = nullptr;
    XftFont* monoFont = nullptr;
    Palette palette{};
    Atom wmDeleteWindowAtom = 0;
    Atom netWmMoveResizeAtom = 0;
    Atom utf8StringAtom = 0;
    Atom clipboardAtom = 0;
    Atom pastePropertyAtom = 0;      // our window property the selection owner writes pasted text into
    WidgetId pasteTargetField = WidgetId::NoWidget;
    int windowWidth = 840;
    int windowHeight = 620;
    int mouseX = -1, mouseY = -1;
    WidgetId hoveredWidget = WidgetId::NoWidget;
    WidgetId focusedWidget = WidgetId::InstallerField;
    bool quitRequested = false;
    bool closeConfirmPending = false;

    // User inputs
    std::string installerPath;
    std::string prefixPath;
    bool addDesktopEntry = true;
    bool cleanCacheAfterwards = true;   // install.sh deletes them by default; unticked passes --keep-cache

    // File browser (an overlay that lists folders and .exe files to pick the installer)
    bool fileBrowserOpen = false;
    std::string fileBrowserDirectory;
    std::vector<std::string> fileBrowserEntries;   // ".." first, folders end with '/'
    int fileBrowserSelection = 0;
    int fileBrowserFirstVisible = 0;

    // Host / backend
    std::string backendDirectory;
    std::string debugLogPath;
    std::vector<std::string> missingHostRequirements;
    bool revitInstalled = false;

    // Backend process
    pid_t backendPid = 0;
    int backendOutputFd = -1;
    std::string partialOutputLine;
    bool backendRunning = false;
    bool backendCancelled = false;
    bool installFinished = false;
    bool installSucceeded = false;
    bool sawDoneLine = false;
    int backendExitCode = -1;
    int currentStep = 0;
    std::string statusText = "Ready.";
    std::vector<std::string> logLines;
    int logScrollOffset = 0;   // lines scrolled up from the bottom
};

// Declarations, alphabetical; the file that defines each is named by its folder above.
void activate_widget(GuiState& state, WidgetId id);
XftColor allocate_color(GuiState& state, const char* hexColor);
void append_log_line(GuiState& state, const std::string& line);
void begin_window_move(GuiState& state, const XButtonEvent& event);
std::string check_host_requirements(GuiState& state);
void choose_file_browser_entry(GuiState& state);
void draw_button(GuiState& state, Rect rect, const std::string& label, bool enabled, bool primary, bool hovered);
void draw_checkbox(GuiState& state, Rect box, const std::string& label, bool checked);
void draw_file_browser(GuiState& state);
void draw_dotted_box_icon(GuiState& state, Rect rect, const XftColor& color);
void draw_frame(GuiState& state);
void draw_rect_outline(GuiState& state, Rect rect, const XftColor& color);
void draw_text(GuiState& state, XftFont* font, const XftColor& color, int x, int baselineY, const std::string& text);
void draw_text_field(GuiState& state, Rect rect, const std::string& label, const std::string& value, bool focused);
bool edit_text_field(std::string& value, XKeyEvent& event);
std::string expand_home_directory(const std::string& path);
void fill_rect(GuiState& state, Rect rect, const XftColor& color);
std::string find_backend_directory();
std::string find_executable_in_path(const std::string& name);
std::string find_installer_executable();
void finish_backend(GuiState& state, int waitStatus);
void handle_event(GuiState& state, XEvent& event);
bool handle_file_browser_event(GuiState& state, XEvent& event);
void install_signal_handlers(GuiState& state);
WidgetId hit_test(const GuiState& state, int x, int y);
bool is_revit_installed(const std::string& prefixPath);
Rect layout_rect(const GuiState& state, WidgetId id);
bool launch_revit(GuiState& state);
int measure_text_width(GuiState& state, XftFont* font, const std::string& text);
void open_file_browser(GuiState& state);
bool open_window(GuiState& state);
bool parse_command_line(int argc, char** argv, CommandLineOptions& options);
bool poll_backend_exit(GuiState& state);
void read_backend_output(GuiState& state);
bool read_file_browser_directory(GuiState& state, const std::string& directory);
bool receive_clipboard_paste(GuiState& state, const XSelectionEvent& event);
void request_clipboard_paste(GuiState& state, Atom selection);
void request_close(GuiState& state);
void run_event_loop(GuiState& state);
void run_host_check(GuiState& state);
bool save_back_buffer_ppm(GuiState& state, const std::string& path);
bool start_backend(GuiState& state);
void stop_backend(GuiState& state);
void write_debug_log(GuiState& state, const std::string& message);
