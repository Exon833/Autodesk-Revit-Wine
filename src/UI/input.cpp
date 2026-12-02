// Input: widget layout and hit testing, X event handling, widget actions and text editing.
#include "installer_gui.h"
#include <X11/Xutil.h>
#include <X11/keysym.h>

// Computes where each widget sits for the current window size.
Rect layout_rect(const GuiState& state, WidgetId id) {
    const int margin = 20, width = state.windowWidth, height = state.windowHeight;
    const int contentWidth = width - 2 * margin;
    switch (id) {
        case WidgetId::TitleBar:          return {0, 0, width, kTitleBarHeight};
        case WidgetId::MinimizeButton:    return {width - 2 * kTitleBarHeight, 0, kTitleBarHeight, kTitleBarHeight};
        case WidgetId::CloseButton:       return {width - kTitleBarHeight, 0, kTitleBarHeight, kTitleBarHeight};
        case WidgetId::InstallerField:    return {margin, 94, contentWidth - 120, 34};
        case WidgetId::BrowseButton:      return {margin + contentWidth - 110, 94, 110, 34};
        case WidgetId::PrefixField:       return {margin, 160, contentWidth, 34};
        case WidgetId::DesktopCheckbox:   return {margin, 208, 20, 20};
        case WidgetId::CleanCacheCheckbox:return {margin, 236, 20, 20};
        case WidgetId::CheckButton:       return {margin, 274, 130, 36};
        case WidgetId::InstallButton:     return {margin + 142, 274, 150, 36};
        case WidgetId::CancelButton:      return {margin + 304, 274, 130, 36};
        case WidgetId::LaunchButton:      return {margin + 446, 274, 150, 36};
        case WidgetId::LogPane:           return {margin, 366, contentWidth, height - 366 - margin};
        case WidgetId::FileBrowserList:   return {margin + 12, kTitleBarHeight + 68, contentWidth - 24, height - kTitleBarHeight - 124};
        default:                          return {};
    }
}

// Returns the widget under a point (title bar last, so its buttons win).
WidgetId hit_test(const GuiState& state, int x, int y) {
    for (WidgetId id : {WidgetId::CloseButton, WidgetId::MinimizeButton, WidgetId::InstallerField, WidgetId::BrowseButton, WidgetId::PrefixField,
                        WidgetId::CheckButton, WidgetId::InstallButton, WidgetId::CancelButton, WidgetId::LaunchButton,
                        WidgetId::LogPane, WidgetId::TitleBar}) {
        if (layout_rect(state, id).contains(x, y)) return id;
    }
    // Checkbox hit areas include their labels.
    for (WidgetId id : {WidgetId::DesktopCheckbox, WidgetId::CleanCacheCheckbox}) {
        Rect box = layout_rect(state, id);
        if (Rect{box.x, box.y - 4, 420, box.height + 8}.contains(x, y)) return id;
    }
    return WidgetId::NoWidget;
}

// Dispatches one X event: input, redraws, window changes.
void handle_event(GuiState& state, XEvent& event) {
    if (state.fileBrowserOpen && (event.type == KeyPress || event.type == ButtonPress)) {
        if (handle_file_browser_event(state, event)) draw_frame(state);
        return;
    }
    bool redraw = false;
    switch (event.type) {
        case Expose:
            if (event.xexpose.count == 0) redraw = true;
            break;
        case ConfigureNotify:
            if (event.xconfigure.width != state.windowWidth || event.xconfigure.height != state.windowHeight) {
                state.windowWidth = event.xconfigure.width;
                state.windowHeight = event.xconfigure.height;
                XftDrawDestroy(state.xftDraw);
                XFreePixmap(state.display, state.backBuffer);
                state.backBuffer = XCreatePixmap(state.display, state.window, (unsigned)state.windowWidth, (unsigned)state.windowHeight,
                                                 (unsigned)DefaultDepth(state.display, state.screen));
                state.xftDraw = XftDrawCreate(state.display, state.backBuffer, state.visual, state.colormap);
                redraw = true;
            }
            break;
        case MotionNotify: {
            state.mouseX = event.xmotion.x;
            state.mouseY = event.xmotion.y;
            WidgetId hovered = hit_test(state, state.mouseX, state.mouseY);
            if (hovered != state.hoveredWidget) { state.hoveredWidget = hovered; redraw = true; }
            break;
        }
        case LeaveNotify:
            if (state.hoveredWidget != WidgetId::NoWidget) { state.hoveredWidget = WidgetId::NoWidget; redraw = true; }
            break;
        case ButtonPress: {
            WidgetId target = hit_test(state, event.xbutton.x, event.xbutton.y);
            if (event.xbutton.button == Button4 || event.xbutton.button == Button5) {
                if (target == WidgetId::LogPane) {
                    state.logScrollOffset += event.xbutton.button == Button4 ? 3 : -3;
                    if (state.logScrollOffset < 0) state.logScrollOffset = 0;
                    redraw = true;
                }
                break;
            }
            // Middle click on a field pastes the selected text (PRIMARY), as in other X programs.
            if (event.xbutton.button == Button2 && (target == WidgetId::InstallerField || target == WidgetId::PrefixField)) {
                activate_widget(state, target);
                request_clipboard_paste(state, XA_PRIMARY);
                redraw = true;
                break;
            }
            if (event.xbutton.button != Button1) break;
            redraw = true;
            if (target == WidgetId::TitleBar) begin_window_move(state, event.xbutton);
            else activate_widget(state, target);
            break;
        }
        case KeyPress: {
            KeySym keySymbol = XLookupKeysym(&event.xkey, 0);
            static const WidgetId tabOrder[] = {WidgetId::InstallerField, WidgetId::BrowseButton, WidgetId::PrefixField, WidgetId::DesktopCheckbox,
                                                WidgetId::CleanCacheCheckbox, WidgetId::CheckButton, WidgetId::InstallButton,
                                                WidgetId::CancelButton, WidgetId::LaunchButton};
            const int tabCount = 9;
            bool inField = state.focusedWidget == WidgetId::InstallerField || state.focusedWidget == WidgetId::PrefixField;
            if (keySymbol == XK_Tab || keySymbol == XK_ISO_Left_Tab) {
                int index = 0;
                while (index < tabCount && tabOrder[index] != state.focusedWidget) index++;
                int step = (event.xkey.state & ShiftMask) || keySymbol == XK_ISO_Left_Tab ? -1 : 1;
                state.focusedWidget = tabOrder[((index < tabCount ? index : -1) + step + tabCount) % tabCount];
                redraw = true;
            } else if (keySymbol == XK_Return || keySymbol == XK_KP_Enter || (keySymbol == XK_space && !inField)) {
                activate_widget(state, inField ? WidgetId::InstallButton : state.focusedWidget);
                redraw = true;
            } else if (keySymbol == XK_Escape && state.closeConfirmPending) {
                state.closeConfirmPending = false;
                state.statusText = "Close cancelled; the install keeps running.";
                redraw = true;
            } else if (inField && (((event.xkey.state & ControlMask) && (keySymbol == XK_v || keySymbol == XK_V)) ||
                                   ((event.xkey.state & ShiftMask) && keySymbol == XK_Insert))) {
                request_clipboard_paste(state, state.clipboardAtom);
            } else if (!state.backendRunning && state.focusedWidget == WidgetId::InstallerField) {
                redraw = edit_text_field(state.installerPath, event.xkey);
            } else if (!state.backendRunning && state.focusedWidget == WidgetId::PrefixField) {
                redraw = edit_text_field(state.prefixPath, event.xkey);
                if (redraw) state.revitInstalled = is_revit_installed(expand_home_directory(state.prefixPath));
            }
            break;
        }
        case SelectionNotify:
            redraw = receive_clipboard_paste(state, event.xselection);
            break;
        case ClientMessage:
            if ((Atom)event.xclient.data.l[0] == state.wmDeleteWindowAtom) { request_close(state); redraw = true; }
            break;
        default:
            break;
    }
    if (redraw && !state.quitRequested) draw_frame(state);
}

// Performs a widget's action (mouse click or keyboard activation share this).
void activate_widget(GuiState& state, WidgetId id) {
    switch (id) {
        case WidgetId::CloseButton:        request_close(state); break;
        case WidgetId::MinimizeButton:     XIconifyWindow(state.display, state.window, state.screen); break;
        case WidgetId::InstallerField:
        case WidgetId::PrefixField:        if (!state.backendRunning) state.focusedWidget = id; break;
        case WidgetId::DesktopCheckbox:    if (!state.backendRunning) { state.addDesktopEntry = !state.addDesktopEntry; state.focusedWidget = id; } break;
        case WidgetId::CleanCacheCheckbox: if (!state.backendRunning) { state.cleanCacheAfterwards = !state.cleanCacheAfterwards; state.focusedWidget = id; } break;
        case WidgetId::BrowseButton:       if (!state.backendRunning) open_file_browser(state); break;
        case WidgetId::CheckButton:        if (!state.backendRunning) { run_host_check(state); state.focusedWidget = id; } break;
        case WidgetId::InstallButton:
            if (!state.backendRunning && state.missingHostRequirements.empty()) { state.focusedWidget = id; start_backend(state); }
            break;
        case WidgetId::CancelButton:       stop_backend(state); state.focusedWidget = id; break;
        case WidgetId::LaunchButton:       if (state.revitInstalled && !state.backendRunning) { launch_revit(state); state.focusedWidget = id; } break;
        default: break;
    }
}

// Applies a key press to a text field (printable characters, BackSpace, Ctrl+U clears); returns true when changed.
bool edit_text_field(std::string& value, XKeyEvent& event) {
    char buffer[16] = "";
    KeySym keySymbol = 0;
    int length = XLookupString(&event, buffer, sizeof(buffer) - 1, &keySymbol, nullptr);
    if (keySymbol == XK_BackSpace) {
        if (value.empty()) return false;
        value.pop_back();
        return true;
    }
    if ((event.state & ControlMask) && (keySymbol == XK_u || keySymbol == XK_U)) { value.clear(); return true; }
    if (event.state & ControlMask) return false;
    bool changed = false;
    for (int i = 0; i < length; i++) {
        unsigned char character = (unsigned char)buffer[i];
        if (character >= 32 && character != 127) { value.push_back((char)character); changed = true; }
    }
    return changed;   // shortcut: typing is ASCII only (paste handles UTF-8); add XIM input if users need other scripts
}
