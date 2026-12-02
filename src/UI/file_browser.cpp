// File browser: an overlay inside the main window that lists folders and .exe files, so the Autodesk
// installer can be picked without typing its path (no toolkit file dialog: CLAUDE.md rule 2).
#include "installer_gui.h"
#include <X11/keysym.h>
#include <algorithm>
#include <climits>
#include <cstdlib>
#include <dirent.h>
#include <strings.h>
#include <sys/stat.h>

// Opens the browser in the current installer's folder, else ~/Downloads, else the home folder.
void open_file_browser(GuiState& state) {
    std::string installerPath = expand_home_directory(state.installerPath);
    std::string startDirectory = installerPath.find('/') != std::string::npos ? installerPath.substr(0, installerPath.rfind('/')) : "";
    if (startDirectory.empty() || !read_file_browser_directory(state, startDirectory))
        if (!read_file_browser_directory(state, expand_home_directory("~/Downloads")))
            if (!read_file_browser_directory(state, expand_home_directory("~"))) return;
    state.fileBrowserOpen = true;
    state.focusedWidget = WidgetId::FileBrowserList;
    state.statusText = "Choose the Autodesk installer: arrows and Return, or click twice. Escape closes.";
}

// Lists `directory` into fileBrowserEntries: "../", then folders, then .exe files (hidden ones left out); false if unreadable.
bool read_file_browser_directory(GuiState& state, const std::string& directory) {
    char resolvedDirectory[PATH_MAX];
    if (!realpath(directory.c_str(), resolvedDirectory)) return false;
    DIR* directoryHandle = opendir(resolvedDirectory);
    if (!directoryHandle) {
        write_debug_log(state, std::string("file browser: cannot read ") + resolvedDirectory);
        return false;
    }
    std::string directoryPath = resolvedDirectory;
    std::vector<std::string> folders, executables;
    while (dirent* entry = readdir(directoryHandle)) {
        std::string name = entry->d_name;
        if (name.empty() || name[0] == '.') continue;
        struct stat information{};
        if (stat((directoryPath + "/" + name).c_str(), &information) != 0) continue;
        if (S_ISDIR(information.st_mode)) folders.push_back(name + "/");
        else if (name.size() > 4 && strcasecmp(name.c_str() + name.size() - 4, ".exe") == 0) executables.push_back(name);
    }
    closedir(directoryHandle);
    std::sort(folders.begin(), folders.end());
    std::sort(executables.begin(), executables.end());
    state.fileBrowserDirectory = directoryPath;
    state.fileBrowserEntries.clear();
    if (directoryPath != "/") state.fileBrowserEntries.push_back("../");
    state.fileBrowserEntries.insert(state.fileBrowserEntries.end(), folders.begin(), folders.end());
    // Start on the first .exe when there is one: usually the installer the user came for.
    state.fileBrowserSelection = executables.empty() ? 0 : (int)state.fileBrowserEntries.size();
    state.fileBrowserEntries.insert(state.fileBrowserEntries.end(), executables.begin(), executables.end());
    state.fileBrowserFirstVisible = 0;
    write_debug_log(state, "file browser: " + directoryPath + " (" + std::to_string(folders.size()) + " folders, " +
                           std::to_string(executables.size()) + " .exe files)");
    return true;
}

// Acts on the selected entry: a folder is opened, an .exe becomes the installer path and closes the browser.
void choose_file_browser_entry(GuiState& state) {
    if (state.fileBrowserEntries.empty()) return;
    const std::string entry = state.fileBrowserEntries[(size_t)state.fileBrowserSelection];
    if (entry.back() == '/') {
        std::string target = entry == "../" ? state.fileBrowserDirectory.substr(0, state.fileBrowserDirectory.rfind('/'))
                                            : state.fileBrowserDirectory + "/" + entry.substr(0, entry.size() - 1);
        if (!read_file_browser_directory(state, target.empty() ? "/" : target)) state.statusText = "Cannot open folder " + target;
        return;
    }
    state.installerPath = (state.fileBrowserDirectory == "/" ? "" : state.fileBrowserDirectory) + "/" + entry;
    state.fileBrowserOpen = false;
    state.focusedWidget = WidgetId::InstallButton;
    state.statusText = "Installer: " + state.installerPath;
    write_debug_log(state, "file browser: installer chosen: " + state.installerPath);
}

// Handles keys and clicks while the browser is open; returns true when the window needs a redraw.
bool handle_file_browser_event(GuiState& state, XEvent& event) {
    const int entryCount = (int)state.fileBrowserEntries.size();
    Rect list = layout_rect(state, WidgetId::FileBrowserList);
    const int rowHeight = state.uiFont->ascent + state.uiFont->descent + 8;
    const int visibleRows = list.height / rowHeight;
    auto closeBrowser = [&state]() {
        state.fileBrowserOpen = false;
        state.focusedWidget = WidgetId::BrowseButton;
        state.statusText = "Ready.";
    };
    if (event.type == KeyPress) {
        KeySym keySymbol = XLookupKeysym(&event.xkey, 0);
        int moveBy = keySymbol == XK_Up ? -1 : keySymbol == XK_Down ? 1 : keySymbol == XK_Page_Up ? -visibleRows
                   : keySymbol == XK_Page_Down ? visibleRows : keySymbol == XK_Home ? -entryCount : keySymbol == XK_End ? entryCount : 0;
        if (moveBy != 0) state.fileBrowserSelection = std::clamp(state.fileBrowserSelection + moveBy, 0, std::max(0, entryCount - 1));
        else if (keySymbol == XK_Return || keySymbol == XK_KP_Enter) choose_file_browser_entry(state);
        else if (keySymbol == XK_BackSpace && entryCount > 0 && state.fileBrowserEntries[0] == "../") {
            state.fileBrowserSelection = 0;
            choose_file_browser_entry(state);
        } else if (keySymbol == XK_Escape) closeBrowser();
        else return false;
        return true;
    }
    if (event.type == ButtonPress) {
        if (event.xbutton.button == Button4 || event.xbutton.button == Button5) {
            state.fileBrowserFirstVisible += event.xbutton.button == Button4 ? -3 : 3;
            state.fileBrowserFirstVisible = std::clamp(state.fileBrowserFirstVisible, 0, std::max(0, entryCount - visibleRows));
            return true;
        }
        if (event.xbutton.button != Button1) return false;
        Rect overlay = {list.x - 12, list.y - 56, list.width + 24, list.height + 92};
        if (!overlay.contains(event.xbutton.x, event.xbutton.y)) { closeBrowser(); return true; }
        if (!list.contains(event.xbutton.x, event.xbutton.y)) return false;
        int row = state.fileBrowserFirstVisible + (event.xbutton.y - list.y) / rowHeight;
        if (row >= entryCount) return false;
        // Second click on the selected row opens it (works without double-click timing).
        if (row == state.fileBrowserSelection) choose_file_browser_entry(state);
        else state.fileBrowserSelection = row;
        return true;
    }
    return false;
}

// Draws the browser overlay on top of the window contents (called last by draw_frame).
void draw_file_browser(GuiState& state) {
    const Palette& p = state.palette;
    Rect list = layout_rect(state, WidgetId::FileBrowserList);
    Rect overlay = {list.x - 12, list.y - 56, list.width + 24, list.height + 92};
    fill_rect(state, overlay, p.panelBackground);
    draw_rect_outline(state, overlay, p.accent);
    draw_text(state, state.titleFont, p.text, overlay.x + 12, overlay.y + 22, "Choose the Autodesk Revit installer (.exe)");
    std::string directory = state.fileBrowserDirectory;
    while (!directory.empty() && measure_text_width(state, state.uiFont, "…" + directory) > list.width) directory.erase(0, 1);
    draw_text(state, state.uiFont, p.mutedText, overlay.x + 12, overlay.y + 44,
              directory == state.fileBrowserDirectory ? directory : "…" + directory);
    fill_rect(state, list, p.fieldBackground);
    draw_rect_outline(state, list, p.border);

    const int entryCount = (int)state.fileBrowserEntries.size();
    const int rowHeight = state.uiFont->ascent + state.uiFont->descent + 8;
    const int visibleRows = list.height / rowHeight;
    // Keep the selected row on screen after keyboard moves.
    if (state.fileBrowserSelection < state.fileBrowserFirstVisible) state.fileBrowserFirstVisible = state.fileBrowserSelection;
    if (state.fileBrowserSelection >= state.fileBrowserFirstVisible + visibleRows) state.fileBrowserFirstVisible = state.fileBrowserSelection - visibleRows + 1;
    for (int row = 0; row < visibleRows && state.fileBrowserFirstVisible + row < entryCount; row++) {
        int index = state.fileBrowserFirstVisible + row;
        Rect rowRect = {list.x + 1, list.y + row * rowHeight, list.width - 2, rowHeight};
        bool selected = index == state.fileBrowserSelection;
        if (selected) fill_rect(state, rowRect, p.accent);
        const std::string& entry = state.fileBrowserEntries[(size_t)index];
        const XftColor& color = selected ? p.accentText : entry.back() == '/' ? p.mutedText : p.text;
        draw_text(state, state.uiFont, color, rowRect.x + 10, rowRect.y + 4 + state.uiFont->ascent,
                  entry == "../" ? "../  (parent folder)" : entry);
    }
    if (entryCount == 0 || (entryCount == 1 && state.fileBrowserEntries[0] == "../"))
        draw_text(state, state.uiFont, p.mutedText, list.x + 10, list.y + rowHeight + 4 + state.uiFont->ascent, "No folders or .exe files here.");
    draw_text(state, state.uiFont, p.mutedText, overlay.x + 12, overlay.y + overlay.height - 12,
              "Return or a second click opens, Backspace goes up, Escape closes.");
}
