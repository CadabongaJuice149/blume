package blume

/**
 * Middle-end Analysis Passes:
 * 1. Swift-style ARC retain/release insertion for heap/reference objects.
 * 2. Cycle Collector (GC) stack-map root tracking (automatically disabled in --embedded mode).
 * 3. Λ/Ω contract pass confirmation (proved proofs erased, residual contracts kept).
 */
class ArcGcPasses(private val embeddedMode: Boolean) {

    fun run(module: BumirModule) {
        for (fn in module.functions) {
            insertArcOps(fn)
            if (!embeddedMode && !fn.isEmbedded) {
                insertGcRoots(fn)
            }
        }
    }

    private fun insertArcOps(fn: BumirFunction) {
        if (fn.arcVars.isEmpty()) return

        // Retain incoming ARC parameters at entry block
        val entry = fn.blocks.firstOrNull() ?: return
        val entryRetains = mutableListOf<BumirInst>()
        for (p in fn.params) {
            if (p.isARC) entryRetains.add(BumirInst.ArcRetain(p.reg, fn.sourceLine))
        }
        entry.insts.addAll(0, entryRetains)

        // Track locally allocated/copied ARC values and release them before Return (except returned reg)
        for (block in fn.blocks) {
            val term = block.term
            if (term is Terminator.Return) {
                val retReg = term.value
                // If returning a local ARC value, retain it before releasing locals
                if (retReg != null && retReg in fn.arcVars) {
                    block.insts.add(BumirInst.ArcRetain(retReg, fn.sourceLine))
                }
                for (arcReg in fn.arcVars) {
                    if (arcReg != retReg) {
                        block.insts.add(BumirInst.ArcRelease(arcReg, fn.sourceLine))
                    }
                }
            }
        }
    }

    private fun insertGcRoots(fn: BumirFunction) {
        if (fn.arcVars.isEmpty()) return
        val entry = fn.blocks.firstOrNull() ?: return
        val rootsToAdd = mutableListOf<BumirInst>()
        for (block in fn.blocks) {
            for (inst in block.insts) {
                if (inst is BumirInst.AllocObj && inst.isClass) {
                    fn.gcStackMapSlots.add(inst.dest)
                    rootsToAdd.add(BumirInst.GcRoot(inst.dest, inst.typeName, inst.line))
                }
            }
        }
        // Attach GC root metadata right after allocation
        for (block in fn.blocks) {
            val expanded = mutableListOf<BumirInst>()
            for (inst in block.insts) {
                expanded.add(inst)
                if (inst is BumirInst.AllocObj && inst.isClass) {
                    expanded.add(BumirInst.GcRoot(inst.dest, inst.typeName, inst.line))
                }
            }
            block.insts.clear()
            block.insts.addAll(expanded)
        }
    }
}
