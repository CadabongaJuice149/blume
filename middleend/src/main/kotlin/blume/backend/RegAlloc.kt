package blume.backend

/**
 * Linear-Scan Register Allocator.
 * Assigns hot virtual registers to callee-saved physical registers (surviving function calls)
 * and spills remaining virtual registers to deterministic RBP/FP-relative stack slots.
 */
sealed class Location {
    data class Reg(val index: Int, val name: String) : Location()
    data class Spill(val slotIndex: Int) : Location()
}

data class RegAllocResult(
    val locations: Map<String, Location>,
    val spillCount: Int,
    val usedPhysRegs: Set<Int>
)

class LinearScanRegAlloc(private val arch: TargetArch) {

    // Callee-saved register pools so allocations stay valid across nested calls!
    private val physPool: List<Pair<Int, String>> = when (arch) {
        // x86_64: RBX(3), R12(12), R13(13), R14(14), R15(15)
        TargetArch.X86_64 -> listOf(3 to "rbx", 12 to "r12", 13 to "r13", 14 to "r14", 15 to "r15")
        // ARM64: X19..X26
        TargetArch.ARM64 -> (19..26).map { it to "x$it" }
    }

    private data class Interval(val vreg: String, var start: Int, var end: Int)

    fun allocate(fn: MachFunction): RegAllocResult {
        val intervals = LinkedHashMap<String, Interval>()
        var pos = 0

        fun touch(v: String, p: Int) {
            val iv = intervals[v]
            if (iv == null) intervals[v] = Interval(v, p, p)
            else {
                if (p < iv.start) iv.start = p
                if (p > iv.end) iv.end = p
            }
        }

        // Parameters are live from position 0
        for (p in fn.params) touch(p, 0)
        pos = 1

        // Linearize instructions & compute conservative live intervals (extending across back-edges)
        val blockStart = HashMap<String, Int>()
        for (b in fn.blocks) {
            blockStart[b.label] = pos
            for (inst in b.insts) {
                for (u in inst.uses) touch(u, pos)
                inst.def?.let { touch(it, pos) }
                // Extend live ranges over backward jumps (loops)
                if (inst is MachInst.Jump) {
                    val targetPos = blockStart[inst.target]
                    if (targetPos != null && targetPos <= pos) {
                        for (iv in intervals.values) {
                            if (iv.start <= targetPos && iv.end >= targetPos) iv.end = maxOf(iv.end, pos)
                        }
                    }
                }
                if (inst is MachInst.CondJump) {
                    for (tgt in listOf(inst.thenTarget, inst.elseTarget)) {
                        val targetPos = blockStart[tgt]
                        if (targetPos != null && targetPos <= pos) {
                            for (iv in intervals.values) {
                                if (iv.start <= targetPos && iv.end >= targetPos) iv.end = maxOf(iv.end, pos)
                            }
                        }
                    }
                }
                pos++
            }
        }

        val sorted = intervals.values.sortedBy { it.start }
        val active = mutableListOf<Pair<Interval, Pair<Int, String>>>()
        val freeRegs = ArrayDeque(physPool)
        val locations = LinkedHashMap<String, Location>()
        val usedPhys = LinkedHashSet<Int>()
        var spillSlots = 0

        for (iv in sorted) {
            // Expire old intervals
            val expired = active.filter { it.first.end < iv.start }
            for (e in expired) {
                active.remove(e)
                freeRegs.addLast(e.second)
            }

            if (freeRegs.isNotEmpty()) {
                val reg = freeRegs.removeFirst()
                locations[iv.vreg] = Location.Reg(reg.first, reg.second)
                usedPhys.add(reg.first)
                active.add(iv to reg)
                active.sortBy { it.first.end }
            } else {
                // Spill the interval ending furthest in the future
                val lastActive = active.lastOrNull()
                if (lastActive != null && lastActive.first.end > iv.end) {
                    val stolenReg = lastActive.second
                    locations[lastActive.first.vreg] = Location.Spill(spillSlots++)
                    locations[iv.vreg] = Location.Reg(stolenReg.first, stolenReg.second)
                    active.removeAt(active.lastIndex)
                    active.add(iv to stolenReg)
                    active.sortBy { it.first.end }
                } else {
                    locations[iv.vreg] = Location.Spill(spillSlots++)
                }
            }
        }

        return RegAllocResult(locations, spillSlots, usedPhys)
    }
}
