#ifdef STRAT_DDK
#include <ntddk.h>
#elif defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#define _WIN32_WINNT 0x0A00
#define PSAPI_VERSION 2
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <winternl.h>
#include <ntstatus.h>
#include <bcrypt.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <psapi.h>
#include <tlhelp32.h>
#include <io.h>
#include <fcntl.h>
#include <stdint.h>
#include <stddef.h>
#else
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <limits.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <spawn.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/quota.h>
#include <sys/random.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#ifdef __linux__
#include <dlfcn.h>
#include <grp.h>
#include <linux/fs.h>
#include <netpacket/packet.h>
#include <sys/epoll.h>
#include <sys/statvfs.h>
#include <sys/timerfd.h>
#else
#include <crt_externs.h>
#include <libproc.h>
#include <mach/mach_time.h>
#if __has_include(<mach/mach_host.h>) && __has_include(<mach/mach_port.h>)
#include <mach/mach.h>
#else
#include <mach/vm_statistics.h>
#include <mach/processor_info.h>
#include <mach/host_info.h>
extern "C" {
mach_port_t mach_host_self(void);
mach_port_t task_self_trap(void);
kern_return_t mach_port_deallocate(mach_port_t, mach_port_t);
kern_return_t vm_deallocate(mach_port_t, vm_address_t, vm_size_t);
kern_return_t host_statistics64(mach_port_t, int, int *, mach_msg_type_number_t *);
kern_return_t host_processor_info(mach_port_t, int, natural_t *, int **, mach_msg_type_number_t *);
}
#endif
#include <net/route.h>
#include <os/lock.h>
#include <sys/clonefile.h>
#include <sys/event.h>
#include <sys/mount.h>
#include <sys/sysctl.h>
#define dqb_curspace dqb_curbytes
#define st_atim st_atimespec
#define st_ctim st_ctimespec
#define st_mtim st_mtimespec
#endif
#endif
