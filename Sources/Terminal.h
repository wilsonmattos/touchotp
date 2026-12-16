#pragma once
int otp_begin(void);
int otp_read(int milliseconds);
void otp_end(void);
int otp_width(void);
int otp_rows(void);
#ifdef __APPLE__
int otp_hotkey(void (*callback)(void));
#endif
