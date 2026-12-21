package blume.backend

/**
 * Basic-Block Latency-Aware Instruction Scheduler.
 * Reorders pure instructions within each basic block between side-effecting barriers
 * (calls, stores, branches) using list scheduling prioritized by instruction latency,
 * strictly preserving RAW, WAR, and WAW dependencies.
 */
class InstructionScheduler {

    fun schedule(module: MachModule) {
        for (fn in module.functions) {
            for (block in fn.blocks) {
                scheduleBlock(block)
            }
        }
    }

    private fun scheduleBlock(block: MachBlock) {
        if (block.insts.size <= 2) return
        val result = mutableListOf<MachInst>()
        val window = mutableListOf<MachInst>()

        for (inst in block.insts) {
            if (inst.hasSideEffect) {
                if (window.size > 1) result.addAll(listSchedule(window)) else result.addAll(window)
                window.clear()
                result.add(inst)
            } else {
                window.add(inst)
            }
        }
        if (window.size > 1) result.addAll(listSchedule(window)) else result.addAll(window)
        block.insts.clear()
        block.insts.addAll(result)
    }

    private fun listSchedule(insts: List<MachInst>): List<MachInst> {
        val n = insts.size
        val preds = Array(n) { mutableSetOf<Int>() }
        val succs = Array(n) { mutableSetOf<Int>() }

        // Build DAG edges for RAW, WAR, WAW dependencies
        for (i in 0 until n) {
            val di = insts[i].def
            val ui = insts[i].uses
            for (j in i + 1 until n) {
                val dj = insts[j].def
                val uj = insts[j].uses
                val raw = di != null && di in uj
                val war = dj != null && dj in ui
                val waw = di != null && dj != null && di == dj
                if (raw || war || waw) {
                    preds[j].add(i)
                    succs[i].add(j)
                }
            }
        }

        // Compute critical-path priority (height)
        val height = IntArray(n)
        for (i in n - 1 downTo 0) {
            var maxSucc = 0
            for (s in succs[i]) maxSucc = maxOf(maxSucc, height[s])
            height[i] = insts[i].latency + maxSucc
        }

        val ready = mutableListOf<Int>()
        for (i in 0 until n) if (preds[i].isEmpty()) ready.add(i)
        val scheduled = mutableListOf<MachInst>()

        while (ready.isNotEmpty()) {
            // Pick highest critical-path latency (stable tie-breaker: earliest original index)
            ready.sortWith(compareByDescending<Int> { height[it] }.thenBy { it })
            val pick = ready.removeAt(0)
            scheduled.add(insts[pick])
            for (s in succs[pick]) {
                preds[s].remove(pick)
                if (preds[s].isEmpty()) ready.add(s)
            }
        }
        return scheduled
    }
}
