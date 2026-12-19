// Read the child compiler's own ledgers while it runs, without injecting code.
#include <libproc.h>
#include <sys/resource.h>

int observe(pid_t child, uint64_t *values) {
    struct rusage_info_v4 usage = {0};
    if (proc_pid_rusage(child, RUSAGE_INFO_V4, (rusage_info_t *)&usage))
        return -1;
    values[0] = usage.ri_resident_size;
    values[1] = usage.ri_phys_footprint;
    values[2] = usage.ri_lifetime_max_phys_footprint;
    return 0;
}
