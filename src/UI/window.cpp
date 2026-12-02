// The main window: opening it, colours, moving, closing, the event loop and the self-test image.
#include "installer_gui.h"
#include <X11/Xutil.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sys/select.h>
#include <unistd.h>

// Opens the display and creates the undecorated main window, its back buffer, fonts and palette.
bool open_window(GuiState& state) {
    state.display = XOpenDisplay(nullptr);
    if (!state.display) return false;
    state.screen = DefaultScreen(state.display);
    state.visual = DefaultVisual(state.display, state.screen);
    state.colormap = DefaultColormap(state.display, state.screen);
    Window root = RootWindow(state.display, state.screen);
    int x = (DisplayWidth(state.display, state.screen) - state.windowWidth) / 2;
    int y = (DisplayHeight(state.display, state.screen) - state.windowHeight) / 2;
    XSetWindowAttributes attributes{};
    attributes.background_pixel = BlackPixel(state.display, state.screen);
    attributes.event_mask = ExposureMask | KeyPressMask | ButtonPressMask | ButtonReleaseMask |
                            PointerMotionMask | StructureNotifyMask | LeaveWindowMask;
    state.window = XCreateWindow(state.display, root, x < 0 ? 0 : x, y < 0 ? 0 : y,
                                 (unsigned)state.windowWidth, (unsigned)state.windowHeight, 0,
                                 CopyFromParent, InputOutput, CopyFromParent,
                                 CWBackPixel | CWEventMask, &attributes);
    // Own window decorations: ask the window manager for no frame (Motif hints, honoured by KWin, Mutter, Xfwm...).
    Atom motifHintsAtom = XInternAtom(state.display, "_MOTIF_WM_HINTS", False);
    long motifHints[5] = {2 /* MWM_HINTS_DECORATIONS */, 0, 0 /* no decorations */, 0, 0};
    XChangeProperty(state.display, state.window, motifHintsAtom, motifHintsAtom, 32, PropModeReplace,
                    (unsigned char*)motifHints, 5);
    state.wmDeleteWindowAtom = XInternAtom(state.display, "WM_DELETE_WINDOW", False);
    XSetWMProtocols(state.display, state.window, &state.wmDeleteWindowAtom, 1);
    state.netWmMoveResizeAtom = XInternAtom(state.display, "_NET_WM_MOVERESIZE", False);
    XStoreName(state.display, state.window, kWindowTitle);
    Atom netWmNameAtom = XInternAtom(state.display, "_NET_WM_NAME", False);
    Atom utf8StringAtom = XInternAtom(state.display, "UTF8_STRING", False);
    state.utf8StringAtom = utf8StringAtom;
    state.clipboardAtom = XInternAtom(state.display, "CLIPBOARD", False);
    state.pastePropertyAtom = XInternAtom(state.display, "REVIT_WINE_INSTALLER_PASTE", False);
    // _NET_WM_PID lets window managers (and tests/gui_event_sender) tell our window from other instances.
    long processId = (long)getpid();
    XChangeProperty(state.display, state.window, XInternAtom(state.display, "_NET_WM_PID", False), XA_CARDINAL, 32,
                    PropModeReplace, (unsigned char*)&processId, 1);
    XChangeProperty(state.display, state.window, netWmNameAtom, utf8StringAtom, 8, PropModeReplace,
                    (const unsigned char*)kWindowTitle, (int)std::strlen(kWindowTitle));
    XClassHint classHint{};
    char resourceName[] = "revit-wine-installer", resourceClass[] = "RevitWineInstaller";
    classHint.res_name = resourceName;
    classHint.res_class = resourceClass;
    XSetClassHint(state.display, state.window, &classHint);
    XSizeHints sizeHints{};
    sizeHints.flags = PMinSize;
    sizeHints.min_width = 640;
    sizeHints.min_height = 540;   // keeps at least ~8 log lines visible
    XSetWMNormalHints(state.display, state.window, &sizeHints);

    state.graphicsContext = XCreateGC(state.display, state.window, 0, nullptr);
    state.backBuffer = XCreatePixmap(state.display, state.window, (unsigned)state.windowWidth,
                                     (unsigned)state.windowHeight, (unsigned)DefaultDepth(state.display, state.screen));
    state.xftDraw = XftDrawCreate(state.display, state.backBuffer, state.visual, state.colormap);
    state.uiFont = XftFontOpenName(state.display, state.screen, "sans-serif:size=11");
    state.titleFont = XftFontOpenName(state.display, state.screen, "sans-serif:bold:size=11");
    state.monoFont = XftFontOpenName(state.display, state.screen, "monospace:size=10");
    // Fallback: fontconfig always resolves "sans-serif"/"monospace", but never run without a font.
    if (!state.uiFont) state.uiFont = XftFontOpenName(state.display, state.screen, "fixed");
    if (!state.titleFont) state.titleFont = state.uiFont;
    if (!state.monoFont) state.monoFont = state.uiFont;
    if (!state.uiFont) return false;

    Palette& p = state.palette;
    p.windowBackground   = allocate_color(state, "#1b1d23");
    p.titleBarBackground = allocate_color(state, "#10121a");
    p.panelBackground    = allocate_color(state, "#23262e");
    p.fieldBackground    = allocate_color(state, "#14161c");
    p.border             = allocate_color(state, "#454b58");
    p.text               = allocate_color(state, "#eef0f4");
    p.mutedText          = allocate_color(state, "#aab0bd");
    p.accent             = allocate_color(state, "#2b6cd9");
    p.accentHover        = allocate_color(state, "#245fc4");   // white on it: 5.9:1
    p.accentText         = allocate_color(state, "#ffffff");
    p.danger             = allocate_color(state, "#f2656b");   // on window bg: 5.5:1
    p.success            = allocate_color(state, "#3fb950");
    p.progressTrack      = allocate_color(state, "#2f333d");

    XMapWindow(state.display, state.window);
    XFlush(state.display);
    return true;
}

// Allocates an Xft color from a "#rrggbb" string.
XftColor allocate_color(GuiState& state, const char* hexColor) {
    unsigned long rgb = std::strtoul(hexColor + 1, nullptr, 16);
    XRenderColor renderColor{};
    renderColor.red = (unsigned short)(((rgb >> 16) & 0xff) * 257);
    renderColor.green = (unsigned short)(((rgb >> 8) & 0xff) * 257);
    renderColor.blue = (unsigned short)((rgb & 0xff) * 257);
    renderColor.alpha = 0xffff;
    XftColor color{};
    XftColorAllocValue(state.display, state.visual, state.colormap, &renderColor, &color);
    return color;
}

// Asks the window manager to start moving the window (our own title bar drag).
void begin_window_move(GuiState& state, const XButtonEvent& event) {
    XUngrabPointer(state.display, CurrentTime);
    XEvent message{};
    message.xclient.type = ClientMessage;
    message.xclient.window = state.window;
    message.xclient.message_type = state.netWmMoveResizeAtom;
    message.xclient.format = 32;
    message.xclient.data.l[0] = event.x_root;
    message.xclient.data.l[1] = event.y_root;
    message.xclient.data.l[2] = 8;   // _NET_WM_MOVERESIZE_MOVE
    message.xclient.data.l[3] = event.button;
    message.xclient.data.l[4] = 1;   // source: normal application
    XSendEvent(state.display, RootWindow(state.display, state.screen), False,
               SubstructureRedirectMask | SubstructureNotifyMask, &message);
    XFlush(state.display);
}

// Handles the close button / WM_DELETE_WINDOW: a running install needs a second click to abort.
void request_close(GuiState& state) {
    if (state.backendRunning && !state.closeConfirmPending) {
        state.closeConfirmPending = true;
        state.statusText = "Install running: press Cancel to stop it, or Close again to abort and quit.";
        return;
    }
    if (state.backendRunning) stop_backend(state);
    state.quitRequested = true;
}

// Main loop: waits on the X connection and the backend pipe at once, so the UI never blocks.
void run_event_loop(GuiState& state) {
    int xFd = ConnectionNumber(state.display);
    while (!state.quitRequested) {
        while (XPending(state.display) && !state.quitRequested) {
            XEvent event;
            XNextEvent(state.display, &event);
            handle_event(state, event);
        }
        if (state.quitRequested) break;
        fd_set readable;
        FD_ZERO(&readable);
        FD_SET(xFd, &readable);
        int maxFd = xFd;
        if (state.backendOutputFd >= 0) { FD_SET(state.backendOutputFd, &readable); if (state.backendOutputFd > maxFd) maxFd = state.backendOutputFd; }
        timeval timeout{0, 250000};
        select(maxFd + 1, &readable, nullptr, nullptr, &timeout);
        if (state.backendOutputFd >= 0 && FD_ISSET(state.backendOutputFd, &readable)) { read_backend_output(state); draw_frame(state); }
        if (poll_backend_exit(state)) draw_frame(state);
    }
}

// Saves the back buffer as a binary PPM (for the --self-test visual check).
bool save_back_buffer_ppm(GuiState& state, const std::string& path) {
    XImage* image = XGetImage(state.display, state.backBuffer, 0, 0, (unsigned)state.windowWidth,
                              (unsigned)state.windowHeight, AllPlanes, ZPixmap);
    if (!image) return false;
    FILE* file = std::fopen(path.c_str(), "wb");
    if (!file) { XDestroyImage(image); return false; }
    std::fprintf(file, "P6\n%d %d\n255\n", state.windowWidth, state.windowHeight);
    auto shiftFor = [](unsigned long mask) { int shift = 0; while (mask && !(mask & 1)) { mask >>= 1; shift++; } return shift; };
    // A pixmap's XImage carries no channel masks; the visual's masks apply (24-bit RGB fallback).
    unsigned long redMask = state.visual->red_mask ? state.visual->red_mask : 0xff0000;
    unsigned long greenMask = state.visual->green_mask ? state.visual->green_mask : 0x00ff00;
    unsigned long blueMask = state.visual->blue_mask ? state.visual->blue_mask : 0x0000ff;
    int redShift = shiftFor(redMask), greenShift = shiftFor(greenMask), blueShift = shiftFor(blueMask);
    for (int y = 0; y < state.windowHeight; y++) {
        for (int x = 0; x < state.windowWidth; x++) {
            unsigned long pixel = XGetPixel(image, x, y);
            unsigned char rgb[3] = {(unsigned char)((pixel & redMask) >> redShift),
                                    (unsigned char)((pixel & greenMask) >> greenShift),
                                    (unsigned char)((pixel & blueMask) >> blueShift)};
            std::fwrite(rgb, 1, 3, file);
        }
    }
    std::fclose(file);
    XDestroyImage(image);
    return true;
}
