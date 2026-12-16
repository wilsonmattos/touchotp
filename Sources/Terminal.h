#pragma once
int otp_begin(void);
int otp_read(int milliseconds);
void otp_end(void);
int otp_width(void);
int otp_rows(void);
#ifdef __APPLE__
int otp_hotkey_handler(void (*callback)(void));
int otp_hotkey_set(unsigned int key, unsigned int modifiers);
void otp_hotkey_clear(void);
#endif
