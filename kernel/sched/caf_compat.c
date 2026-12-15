// SPDX-License-Identifier: GPL-2.0
/*
 * CAF scheduler ABI compatibility.
 *
 * kernel/sched/ was replaced by the HeliumStudio stack (CASS + FIE + EEVDF),
 * which never carried the CAF extensions implemented here. The callers outside
 * the scheduler are part of this tree's userspace and driver ABI, so the
 * symbols are kept alive:
 *
 * - /proc/sys/kernel/sched_lib_name and .../sched_lib_mask_force are read by
 *   perfd and consulted by drivers/cpufreq/cpufreq.c to decide when
 *   cpuinfo_max_freq should report the cached value. The library scan that
 *   backed the decision only ever matched the WALT "sched_lib" boost, so it
 *   now reports "no match" while the sysctls stay writable.
 * - sched_migrate_to_cpumask_{start,end}() keeps the fs/proc/task_mmu.c
 *   page-table reclaim behaviour, which temporarily pins the reclaiming task
 *   to another CPU and then lazily restores its original affinity.
 * - the core-isolation helpers used by drivers/thermal/cpu_cooling.c relied on
 *   CAF runqueue internals (age_stamp, group capacities, isolation votes) that
 *   the new runqueue does not have. They report failure so thermal skips the
 *   isolation step instead of silently pretending a core was isolated.
 */
#include <linux/cpumask.h>
#include <linux/export.h>
#include <linux/init.h>
#include <linux/percpu.h>
#include "sched.h"
#include <linux/sched/sysctl.h>
#include <linux/slab.h>
#include <linux/string.h>

char sched_lib_name[LIB_PATH_LENGTH];
unsigned int sched_lib_mask_force;

bool is_sched_lib_based_app(pid_t pid)
{
	return false;
}
EXPORT_SYMBOL_GPL(is_sched_lib_based_app);

void sched_migrate_to_cpumask_start(struct cpumask *old_mask,
				    const struct cpumask *dest)
{
	struct task_struct *p = current;

	raw_spin_lock_irq(&p->pi_lock);
	*cpumask_bits(old_mask) = *cpumask_bits(&p->cpus_allowed);
	raw_spin_unlock_irq(&p->pi_lock);

	/*
	 * This will force the current task onto the destination cpumask. It
	 * will sleep when a migration to another CPU is actually needed.
	 */
	set_cpus_allowed_ptr(p, dest);
}

void sched_migrate_to_cpumask_end(const struct cpumask *old_mask,
				  const struct cpumask *dest)
{
	struct task_struct *p = current;

	/*
	 * Check that cpus_allowed didn't change from what it was temporarily
	 * set to earlier. If so, we can go ahead and lazily restore the old
	 * cpumask. There's no need to immediately migrate right now.
	 */
	raw_spin_lock_irq(&p->pi_lock);
	if (*cpumask_bits(&p->cpus_allowed) == *cpumask_bits(dest)) {
		struct rq *rq = this_rq();

		raw_spin_lock(&rq->lock);
		do_set_cpus_allowed(p, old_mask);
		raw_spin_unlock(&rq->lock);
	}
	raw_spin_unlock_irq(&p->pi_lock);
}
EXPORT_SYMBOL_GPL(sched_migrate_to_cpumask_start);
EXPORT_SYMBOL_GPL(sched_migrate_to_cpumask_end);

#ifdef CONFIG_HOTPLUG_CPU
int sched_isolate_count(const cpumask_t *mask, bool include_offline)
{
	cpumask_t count_mask = CPU_MASK_NONE;

	if (include_offline) {
		cpumask_complement(&count_mask, cpu_online_mask);
		cpumask_or(&count_mask, &count_mask, cpu_isolated_mask);
		cpumask_and(&count_mask, &count_mask, mask);
	} else {
		cpumask_and(&count_mask, mask, cpu_isolated_mask);
	}

	return cpumask_weight(&count_mask);
}

int sched_isolate_cpu(int cpu)
{
	return -EOPNOTSUPP;
}

int sched_unisolate_cpu(int cpu)
{
	return 0;
}

int sched_unisolate_cpu_unlocked(int cpu)
{
	return 0;
}
EXPORT_SYMBOL_GPL(sched_isolate_count);
EXPORT_SYMBOL_GPL(sched_isolate_cpu);
EXPORT_SYMBOL_GPL(sched_unisolate_cpu);
EXPORT_SYMBOL_GPL(sched_unisolate_cpu_unlocked);
#endif /* CONFIG_HOTPLUG_CPU */
