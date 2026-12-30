#ifndef _WIN32
#define _GNU_SOURCE
#include "statistics.strat.h"
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/resource.h>
#include <sys/quota.h>
#include <sys/socket.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <arpa/inet.h>
#ifdef __APPLE__
#include <sys/sysctl.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <mach/vm_statistics.h>
#include <mach/processor_info.h>
#include <mach/host_info.h>
#include <net/route.h>
#else
#include <sched.h>
#include <netpacket/packet.h>
#endif

int32_t read_priority(int32_t pid, int32_t *nice) {
  errno = 0;
  *nice = getpriority(PRIO_PROCESS, pid);
  return errno;
}

int32_t change_priority(int32_t pid, int32_t nice) {
  return setpriority(PRIO_PROCESS, pid, nice) < 0 ? errno : 0;
}

int32_t read_affinity(int32_t pid, strat_uint32_buffer *cpus) {
#ifdef __linux__
  cpu_set_t set;
  if (sched_getaffinity(pid, sizeof set, &set) < 0) return errno;
  cpus->length = 0;
  for (int i = 0; i < CPU_SETSIZE; i++) if (CPU_ISSET(i, &set)) {
    if (cpus->length == cpus->capacity) return EOVERFLOW;
    cpus->data[cpus->length++] = i;
  }
  return 0;
#else
  return ENOTSUP;
#endif
}

int32_t change_affinity(int32_t pid, strat_uint32_list cpus) {
#ifdef __linux__
  cpu_set_t set;
  CPU_ZERO(&set);
  for (size_t i = 0; i < cpus.length; i++) {
    if (cpus.data[i] >= CPU_SETSIZE) return EINVAL;
    CPU_SET(cpus.data[i], &set);
  }
  return sched_setaffinity(pid, sizeof set, &set) < 0 ? errno : 0;
#else
  return ENOTSUP;
#endif
}

typedef strat_callback_uint64_uint32_uint64_uint64_uint64_nothing interface_visitor;

static uint32_t link_flags(unsigned flags) {
  return !!(flags & IFF_UP) | (!!(flags & IFF_RUNNING) << 1) | (!!(flags & IFF_LOOPBACK) << 2);
}

#ifdef __APPLE__
static int visit_traffic(interface_visitor visit) {
  int key[] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
  size_t length = 0;
  if (sysctl(key, 6, NULL, &length, NULL, 0) < 0) return errno;
  unsigned char *data = malloc(length);
  if (!data) return ENOMEM;
  if (sysctl(key, 6, data, &length, NULL, 0) < 0) {
    int error = errno;
    free(data);
    return error;
  }
  size_t offset = 0;
  while (length - offset >= 4) {
    struct if_msghdr2 message;
    unsigned short size;
    memcpy(&size, data + offset, sizeof size);
    if (size < 4 || size > length - offset) break;
    if (size >= sizeof message) {
      memcpy(&message, data + offset, sizeof message);
      char name[IF_NAMESIZE];
      if (message.ifm_type == RTM_IFINFO2 && if_indextoname(message.ifm_index, name)) {
        visit.call(visit.context, (uintptr_t)name, link_flags(message.ifm_flags), 0,
                   message.ifm_data.ifi_ibytes, message.ifm_data.ifi_obytes);
      }
    }
    offset += size;
  }
  free(data);
  return offset == length ? 0 : EIO;
}
#endif

int32_t visit_interfaces(interface_visitor visit) {
  struct ifaddrs *addresses;
  if (getifaddrs(&addresses) < 0) return errno;
  for (struct ifaddrs *entry = addresses; entry; entry = entry->ifa_next) {
    if (!entry->ifa_addr) continue;
    char text[INET6_ADDRSTRLEN] = {0};
    void *address = NULL;
    int family = entry->ifa_addr->sa_family;
    if (family == AF_INET) address = &((struct sockaddr_in *)entry->ifa_addr)->sin_addr;
    else if (family == AF_INET6) address = &((struct sockaddr_in6 *)entry->ifa_addr)->sin6_addr;
#ifdef __APPLE__
    else if (family != AF_LINK) continue;
#else
    else if (family != AF_PACKET) continue;
#endif
    if (address && !inet_ntop(family, address, text, sizeof text)) {
      int error = errno;
      freeifaddrs(addresses);
      return error;
    }
    visit.call(visit.context, (uintptr_t)entry->ifa_name, link_flags(entry->ifa_flags), (uintptr_t)text, 0, 0);
  }
  freeifaddrs(addresses);
#ifdef __APPLE__
  return visit_traffic(visit);
#else
  return 0;
#endif
}

int32_t read_quota(const char *volume, int32_t identifier, bool group, strat_uint64_buffer *values) {
  if (values->capacity < 6) return EINVAL;
  struct dqblk quota = {0};
  int command = QCMD(Q_GETQUOTA, group ? GRPQUOTA : USRQUOTA);
#ifdef __APPLE__
  if (quotactl(volume, command, identifier, (void *)&quota) < 0) return errno;
  values->data[0] = quota.dqb_curbytes;
  values->data[1] = quota.dqb_bsoftlimit;
  values->data[2] = quota.dqb_bhardlimit;
#else
  if (quotactl(command, volume, identifier, (void *)&quota) < 0) return errno;
  if (quota.dqb_bsoftlimit > UINT64_MAX / 1024 || quota.dqb_bhardlimit > UINT64_MAX / 1024) return EOVERFLOW;
  values->data[0] = quota.dqb_curspace;
  values->data[1] = quota.dqb_bsoftlimit * 1024;
  values->data[2] = quota.dqb_bhardlimit * 1024;
#endif
  values->data[3] = quota.dqb_curinodes;
  values->data[4] = quota.dqb_isoftlimit;
  values->data[5] = quota.dqb_ihardlimit;
  values->length = 6;
  return 0;
}

#ifdef __APPLE__
extern mach_port_t mach_host_self(void);
extern mach_port_t mach_task_self_;
extern kern_return_t mach_port_deallocate(mach_port_t, mach_port_t);
extern kern_return_t vm_deallocate(mach_port_t, vm_address_t, vm_size_t);
extern kern_return_t host_statistics64(mach_port_t, int, int *, mach_msg_type_number_t *);
extern kern_return_t host_processor_info(mach_port_t, int, natural_t *, int **, mach_msg_type_number_t *);
#endif

int32_t mac_processor_times(strat_uint64_buffer *values) {
#ifdef __APPLE__
  mach_port_t host = mach_host_self();
  natural_t count;
  mach_msg_type_number_t words;
  int *data;
  int status = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &data, &words);
  mach_port_deallocate(mach_task_self_, host);
  if (status) return EIO;
  int error = 0;
  if (words > values->capacity || words != (uint64_t)count * CPU_STATE_MAX) error = EOVERFLOW;
  else {
    processor_cpu_load_info_t loads = (processor_cpu_load_info_t)data;
    values->length = 0;
    for (unsigned i = 0; i < count; i++) {
      values->data[values->length++] = loads[i].cpu_ticks[CPU_STATE_USER];
      values->data[values->length++] = loads[i].cpu_ticks[CPU_STATE_NICE];
      values->data[values->length++] = loads[i].cpu_ticks[CPU_STATE_SYSTEM];
      values->data[values->length++] = loads[i].cpu_ticks[CPU_STATE_IDLE];
    }
  }
  vm_deallocate(mach_task_self_, (vm_address_t)data, words * sizeof(int));
  return error;
#else
  return ENOTSUP;
#endif
}

int32_t mac_vm_pages(uint64_t *available, uint64_t *cached, uint64_t *wired, uint64_t *compressed, uint64_t *reclaimable) {
#ifdef __APPLE__
  mach_port_t host = mach_host_self();
  vm_statistics64_data_t stats = {0};
  mach_msg_type_number_t words = sizeof stats / sizeof(int);
  int status = host_statistics64(host, HOST_VM_INFO64, (int *)&stats, &words);
  mach_port_deallocate(mach_task_self_, host);
  if (status) return EIO;
  *available = stats.free_count;
  *cached = stats.external_page_count;
  *wired = stats.wire_count;
  *compressed = stats.compressor_page_count;
  *reclaimable = stats.purgeable_count;
  return 0;
#else
  return ENOTSUP;
#endif
}

int32_t mac_process_ids(strat_uint32_buffer *ids) {
#ifdef __APPLE__
  if (ids->capacity > INT_MAX / sizeof(int)) return EOVERFLOW;
  int count = proc_listallpids(ids->data, ids->capacity * sizeof(int));
  if (count < 0) return errno;
  if ((size_t)count > ids->capacity) return EOVERFLOW;
  ids->length = count;
  return 0;
#else
  return ENOTSUP;
#endif
}

int32_t mac_process_info(int32_t pid, uint32_t *parent, uint32_t *state, uint64_t *resident, uint64_t *virtual_size,
                         uint64_t *user, uint64_t *system, strat_uint8_buffer *name) {
#ifdef __APPLE__
  struct proc_taskallinfo info;
  if (proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, sizeof info) != sizeof info) return errno ? errno : ESRCH;
  const char *command = info.pbsd.pbi_comm;
  size_t length = strnlen(command, sizeof info.pbsd.pbi_comm);
  if (length > name->capacity) return EOVERFLOW;
  memcpy(name->data, command, length);
  name->length = length;
  *parent = info.pbsd.pbi_ppid;
  *state = info.pbsd.pbi_status;
  *resident = info.ptinfo.pti_resident_size;
  *virtual_size = info.ptinfo.pti_virtual_size;
  mach_timebase_info_data_t timebase;
  if (mach_timebase_info(&timebase) || !timebase.denom) return EIO;
  if (info.ptinfo.pti_total_user > UINT64_MAX / timebase.numer || info.ptinfo.pti_total_system > UINT64_MAX / timebase.numer)
    return EOVERFLOW;
  *user = info.ptinfo.pti_total_user * timebase.numer / timebase.denom;
  *system = info.ptinfo.pti_total_system * timebase.numer / timebase.denom;
  return 0;
#else
  return ENOTSUP;
#endif
}

int32_t mac_argument_size(int32_t pid, uint64_t *size) {
#ifdef __APPLE__
  int key[] = { CTL_KERN, KERN_PROCARGS2, pid };
  size_t length = 0;
  if (sysctl(key, 3, NULL, &length, NULL, 0) < 0) return errno;
  if (length < sizeof(int) || length > ARG_MAX + sizeof(int)) return EOVERFLOW;
  *size = length;
  return 0;
#else
  return ENOTSUP;
#endif
}

int32_t mac_arguments(int32_t pid, strat_uint8_buffer *arguments) {
#ifdef __APPLE__
  int key[] = { CTL_KERN, KERN_PROCARGS2, pid };
  size_t length = arguments->length;
  unsigned char *data = arguments->data;
  if (sysctl(key, 3, data, &length, NULL, 0) < 0) return errno;
  if (length < sizeof(int) || length > arguments->length) return EIO;
  if (length == arguments->length) {
    uint64_t required;
    int error = mac_argument_size(pid, &required);
    if (error) return error;
    if (required > length) return EAGAIN;
  }
  int count;
  memcpy(&count, data, sizeof count);
  if (count < 0) return EIO;
  size_t start = sizeof count;
  while (start < length && data[start]) start++;
  while (start < length && !data[start]) start++;
  size_t end = start;
  while (end < length && count > 0) if (!data[end++]) count--;
  if (count) return EIO;
  memmove(data, data + start, end - start);
  memset(data + end - start, 0, length - (end - start));
  arguments->length = end - start;
  return 0;
#else
  return ENOTSUP;
#endif
}
#endif
