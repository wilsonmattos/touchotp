#include "Terminal.h"
#include <termios.h>
#include <signal.h>
#include <poll.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <stdio.h>
#include <stdlib.h>
#include <errno.h>
static struct termios orig;
static volatile sig_atomic_t stop;
static int active;
static void interrupt(int n) { (void)n; stop = 1; }
void otp_end(void) {
    if (!active) return;
    tcsetattr(0, TCSAFLUSH, &orig);
    fputs("\033[0m\033[2J\033[?25h\033[?1049l",stdout);
    fflush(stdout);
    active = 0;
}
int otp_begin(void) {
    if (!isatty(0) || !isatty(1) || tcgetattr(0,&orig)) return 0;
    struct termios t = orig;
    t.c_lflag &= ~(ICANON|ECHO|IEXTEN);
    t.c_iflag &= ~(IXON|ICRNL);
    t.c_cc[VMIN] = 1; t.c_cc[VTIME] = 0;
    signal(SIGINT,interrupt); signal(SIGTERM,interrupt); signal(SIGHUP,interrupt);
    signal(SIGTSTP,interrupt); signal(SIGQUIT,interrupt);
    if (tcsetattr(0,TCSAFLUSH,&t)) return 0;
    active = 1;
    atexit(otp_end);
    fputs("\033[?1049h\033[?25l",stdout);
    fflush(stdout);
    return 1;
}
int otp_read(int milliseconds) {
    struct pollfd p = {0,POLLIN,0};
    if (stop) return -2;
    int n = poll(&p,1,milliseconds);
    if (stop) return -2;
    if (!n || (n < 0 && errno == EINTR)) return -1;
    unsigned char byte;
    if (n < 0 || !(p.revents & POLLIN) || read(0,&byte,1)!=1) return -2;
    return byte;
}
int otp_width(void) {
    struct winsize ws;
    return ioctl(1,TIOCGWINSZ,&ws)==0 && ws.ws_col ? ws.ws_col : 80;
}
int otp_rows(void) {
    struct winsize ws;
    return ioctl(1,TIOCGWINSZ,&ws)==0 && ws.ws_row ? ws.ws_row : 24;
}
#ifdef __APPLE__
#include <Carbon/Carbon.h>
static void (*show_picker)(void);
static EventHotKeyRef shortcut;
static OSStatus on_hotkey(EventHandlerCallRef next, EventRef event, void *user) {
    (void)next; (void)user;
    EventHotKeyID id;
    OSStatus r = GetEventParameter(event,kEventParamDirectObject,typeEventHotKeyID,
                                  NULL,sizeof(id),NULL,&id);
    if (r == noErr && id.signature == 0x544f5450 && id.id == 1 && show_picker) {
        show_picker();
        return noErr;
    }
    return eventNotHandledErr;
}
int otp_hotkey_handler(void (*callback)(void)) {
    show_picker = callback;
    EventTypeSpec spec = {kEventClassKeyboard,kEventHotKeyPressed};
    return (int)InstallApplicationEventHandler(on_hotkey,1,&spec,NULL,NULL);
}
void otp_hotkey_clear(void) {
    if (shortcut) UnregisterEventHotKey(shortcut);
    shortcut = NULL;
}
int otp_hotkey_set(unsigned int key, unsigned int modifiers) {
    EventHotKeyID id = {0x544f5450,1};
    otp_hotkey_clear();
    return (int)RegisterEventHotKey(key,modifiers,id,GetApplicationEventTarget(),0,&shortcut);
}
#endif
