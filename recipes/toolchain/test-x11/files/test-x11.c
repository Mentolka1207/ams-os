// Программа X11 для проверки Xwayland. Рисует зелёное окно через GLX и пишет в stdout:
//   renderer <чем рисует> direct <1, если напрямую>
//   text <что набрали>            после Enter
//   pasted <буфер обмена>         после F3
// F2 кладёт в буфер обмена «Из X11», Escape закрывает окно.
#include <GL/glx.h>
#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>
#include <locale.h>
#include <stdio.h>
#include <string.h>

static const char copied[] = "Из X11";

int main(void) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    setlocale(LC_ALL, "C.UTF-8");
    XSetLocaleModifiers("");
    Display *display = XOpenDisplay(nullptr);
    if (!display) return puts("нет сервера X11"), 1;
    int want[] = {GLX_RGBA, GLX_DOUBLEBUFFER, GLX_RED_SIZE, 8, None};
    XVisualInfo *visual = glXChooseVisual(display, DefaultScreen(display), want);
    if (!visual) return puts("нет GLX"), 1;
    Window root = DefaultRootWindow(display);
    XSetWindowAttributes attributes = {
        .colormap = XCreateColormap(display, root, visual->visual, AllocNone),
        .event_mask = ExposureMask | KeyPressMask | StructureNotifyMask,
    };
    Window window = XCreateWindow(display, root, 0, 0, 400, 300, 0, visual->depth, InputOutput, visual->visual,
        CWColormap | CWEventMask, &attributes);
    XStoreName(display, window, "X11 test");
    XSetClassHint(display, window, &(XClassHint){.res_name = "test-x11", .res_class = "test-x11"});
    Atom close = XInternAtom(display, "WM_DELETE_WINDOW", False);
    XSetWMProtocols(display, window, &close, 1);
    XMapWindow(display, window);
    GLXContext context = glXCreateContext(display, visual, nullptr, True);
    glXMakeCurrent(display, window, context);
    printf("renderer %s direct %d\n", glGetString(GL_RENDERER), glXIsDirect(display, context));

    XIM method = XOpenIM(display, nullptr, nullptr, nullptr);
    XIC input = method ? XCreateIC(method, XNInputStyle, XIMPreeditNothing | XIMStatusNothing,
        XNClientWindow, window, XNFocusWindow, window, nullptr) : nullptr;
    if (!input) return puts("нет метода ввода"), 1;
    XSetICFocus(input);

    Atom clipboard = XInternAtom(display, "CLIPBOARD", False), utf8 = XInternAtom(display, "UTF8_STRING", False);
    Atom targets = XInternAtom(display, "TARGETS", False);
    char line[256] = "";
    for (;;) {
        XEvent event;
        XNextEvent(display, &event);
        if (XFilterEvent(&event, None)) continue;
        if (event.type == ClientMessage && (Atom)event.xclient.data.l[0] == close) break;
        if (event.type == ConfigureNotify || event.type == Expose) {
            glClearColor(0, 0xaa / 255.f, 0x55 / 255.f, 1);
            glClear(GL_COLOR_BUFFER_BIT);
            glXSwapBuffers(display, window);
        } else if (event.type == KeyPress) {
            char text[32] = "";
            KeySym key = 0;
            int length = Xutf8LookupString(input, &event.xkey, text, sizeof text - 1, &key, nullptr);
            if (key == XK_Escape) break;
            else if (key == XK_F2) XSetSelectionOwner(display, clipboard, window, event.xkey.time);
            else if (key == XK_F3) XConvertSelection(display, clipboard, utf8, utf8, window, event.xkey.time);
            else if (key == XK_Return) printf("text %s\n", line), *line = 0;
            else if (length > 0 && strlen(line) + length < sizeof line) strncat(line, text, length);
        } else if (event.type == SelectionRequest) {
            XSelectionRequestEvent *ask = &event.xselectionrequest;
            XEvent answer = {.xselection = {.type = SelectionNotify, .requestor = ask->requestor,
                .selection = ask->selection, .target = ask->target, .property = ask->property, .time = ask->time}};
            if (ask->target == targets)
                XChangeProperty(display, ask->requestor, ask->property, XA_ATOM, 32, PropModeReplace,
                    (unsigned char *)(Atom[]){targets, utf8}, 2);
            else if (ask->target == utf8)
                XChangeProperty(display, ask->requestor, ask->property, utf8, 8, PropModeReplace,
                    (const unsigned char *)copied, sizeof copied - 1);
            else answer.xselection.property = None;
            XSendEvent(display, ask->requestor, False, 0, &answer);
        } else if (event.type == SelectionNotify) {
            Atom type;
            int format;
            unsigned long count, left;
            unsigned char *data = nullptr;
            if (event.xselection.property != None)
                XGetWindowProperty(display, window, utf8, 0, 1024, True, AnyPropertyType, &type, &format, &count, &left, &data);
            printf("pasted %s\n", data ? (char *)data : "");
            if (data) XFree(data);
        }
    }
    XCloseDisplay(display);
}
