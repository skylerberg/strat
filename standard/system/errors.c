#include "errors.strat.h"

#include <errno.h>

int32_t classify(int32_t number) {
  switch (number) {
    case ENOENT: return 1;
    case EACCES: case EPERM: return 2;
    case EEXIST: return 3;
    case ENOTDIR: return 4;
    case EISDIR: return 5;
    case ENOTEMPTY: return 6;
    case EINVAL: return 7;
    case EINTR: return 8;
    case ETIMEDOUT: case EAGAIN: return 9;
    case EPIPE: return 10;
    case ECONNREFUSED: return 11;
    case ECONNRESET: return 12;
    case ECONNABORTED: return 13;
    case ENOTCONN: return 14;
    case EADDRINUSE: return 15;
    case EADDRNOTAVAIL: return 16;
    case EHOSTUNREACH: case ENETUNREACH: return 17;
    case ENOSPC: return 18;
    case EMFILE: case ENFILE: return 19;
    case ENOSYS: case ENOTSUP: return 20;
    case EBADF: return 21;
    default: return 0;
  }
}
