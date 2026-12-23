#include "terminals.strat.h"

#include <errno.h>
#include <sys/ioctl.h>
#include <termios.h>

int32_t change_raw_mode(int32_t descriptor, bool is_enabled) {
  struct termios settings;
  if (tcgetattr(descriptor, &settings) != 0) return errno;
  tcflag_t input = IXON | ICRNL | BRKINT, local = ICANON | ECHO | ISIG | IEXTEN;
  if (is_enabled) {
    settings.c_iflag &= ~(input | INPCK | ISTRIP);
    settings.c_oflag &= ~(tcflag_t)OPOST;
    settings.c_cflag |= CS8;
    settings.c_lflag &= ~local;
    settings.c_cc[VMIN] = 1;
    settings.c_cc[VTIME] = 0;
  } else {
    settings.c_iflag |= input;
    settings.c_oflag |= OPOST;
    settings.c_lflag |= local;
  }
  return tcsetattr(descriptor, TCSAFLUSH, &settings) == 0 ? 0 : errno;
}

int32_t read_size(int32_t descriptor, uint16_t *columns, uint16_t *rows) {
  struct winsize size;
  if (ioctl(descriptor, TIOCGWINSZ, &size) != 0) return errno;
  *columns = size.ws_col;
  *rows = size.ws_row;
  return 0;
}
