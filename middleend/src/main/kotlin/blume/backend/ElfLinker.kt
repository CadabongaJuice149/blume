package blume.backend

import java.io.ByteArrayOutputStream
import java.io.File

/**
 * Blume-Native ELF64 Linker & Object Writer.
 * Emits standalone Linux x86_64 / ARM64 executables (using raw syscalls, zero libc!)
 * and bare-metal Embedded MCU ELF64 images, with embedded DWARF v4 debug sections.
 */
object ElfLinker {
    private const val BASE_VADDR = 0x00400000L
    private const val PAGE_SIZE = 0x1000

    fun linkExecutable(obj: AssembledObject, outputFile: File, includeDwarf: Boolean = true) {
        val code = obj.code.copyOf()
        val rodata = if (obj.rodata.isEmpty()) byteArrayOf(0) else obj.rodata

        val ehdrSize = 64
        val phdrSize = 56
        val phdrCount = 2 // PT_LOAD (.text) + PT_LOAD (.rodata)
        val textOff = PAGE_SIZE
        val textVaddr = BASE_VADDR + textOff

        val rodataOff = textOff + align(code.size, PAGE_SIZE)
        val rodataVaddr = BASE_VADDR + rodataOff

        // Patch RIP32_RODATA relocations for Linux x86_64
        for (rel in obj.relocs) {
            if (rel.kind == RelocKind.RIP32_RODATA) {
                val targetAddr = rodataVaddr + (obj.rodataOffsets[rel.symbol] ?: 0)
                val nextIp = textVaddr + rel.nextIpOffset
                val delta = (targetAddr - nextIp).toInt()
                patchI32(code, rel.patchOffset, delta)
            }
        }

        // Optional DWARF v4 debug sections
        val dwarf = if (includeDwarf) DwarfWriter.emit(outputFile.name, textVaddr, code.size, obj.fnDebugInfo) else null
        val shstrtab = buildShstrtab(includeDwarf)

        val curAfterRodata = rodataOff + align(rodata.size, 16)
        val dbgAbbrevOff = curAfterRodata
        val dbgInfoOff = dbgAbbrevOff + (dwarf?.debugAbbrev?.size ?: 0)
        val dbgLineOff = dbgInfoOff + (dwarf?.debugInfo?.size ?: 0)
        val shstrOff = dbgLineOff + (dwarf?.debugLine?.size ?: 0)
        val shdrOff = align(shstrOff + shstrtab.bytes.size, 8)
        val shdrCount = if (includeDwarf) 7 else 4 // null, .text, .rodata, [.debug_*], .shstrtab
        val shstrIndex = shdrCount - 1

        val out = ByteArrayOutputStream()

        // --- ELF64 Header (64 bytes) ---
        out.write(byteArrayOf(0x7F, 'E'.code.toByte(), 'L'.code.toByte(), 'F'.code.toByte()))
        out.write(2) // ELFCLASS64
        out.write(1) // ELFDATA2LSB
        out.write(1) // EV_CURRENT
        out.write(if (obj.os == TargetOS.EMBEDDED) 0 else 3) // OSABI: SysV/GNU-Linux
        writeZeros(out, 8)
        writeU16(out, 2) // ET_EXEC
        writeU16(out, if (obj.arch == TargetArch.ARM64) 0xB7 else 0x3E) // EM_AARCH64 / EM_X86_64
        writeU32(out, 1) // EV_CURRENT
        writeU64(out, textVaddr) // e_entry (_blume_start)
        writeU64(out, ehdrSize.toLong()) // e_phoff
        writeU64(out, shdrOff.toLong())  // e_shoff
        writeU32(out, 0) // e_flags
        writeU16(out, ehdrSize)
        writeU16(out, phdrSize)
        writeU16(out, phdrCount)
        writeU16(out, 64) // e_shentsize
        writeU16(out, shdrCount)
        writeU16(out, shstrIndex)

        // --- Program Header 0: PT_LOAD (.text RX) ---
        writeU32(out, 1) // PT_LOAD
        writeU32(out, 5) // PF_R | PF_X
        writeU64(out, textOff.toLong())
        writeU64(out, textVaddr)
        writeU64(out, textVaddr)
        writeU64(out, code.size.toLong())
        writeU64(out, code.size.toLong())
        writeU64(out, PAGE_SIZE.toLong())

        // --- Program Header 1: PT_LOAD (.rodata R) ---
        writeU32(out, 1) // PT_LOAD
        writeU32(out, 4) // PF_R
        writeU64(out, rodataOff.toLong())
        writeU64(out, rodataVaddr)
        writeU64(out, rodataVaddr)
        writeU64(out, rodata.size.toLong())
        writeU64(out, rodata.size.toLong())
        writeU64(out, PAGE_SIZE.toLong())

        // Pad to textOff
        writeZeros(out, textOff - out.size())
        out.write(code)
        writeZeros(out, rodataOff - out.size())
        out.write(rodata)
        writeZeros(out, curAfterRodata - out.size())

        if (dwarf != null) {
            out.write(dwarf.debugAbbrev)
            out.write(dwarf.debugInfo)
            out.write(dwarf.debugLine)
        }
        out.write(shstrtab.bytes)
        writeZeros(out, shdrOff - out.size())

        // --- Section Headers ---
        // 0: SHT_NULL
        writeZeros(out, 64)
        // 1: .text
        writeShdr(out, shstrtab.offsets[".text"]!!, 1, 6L, textVaddr, textOff.toLong(), code.size.toLong(), 16L)
        // 2: .rodata
        writeShdr(out, shstrtab.offsets[".rodata"]!!, 1, 2L, rodataVaddr, rodataOff.toLong(), rodata.size.toLong(), 8L)
        if (dwarf != null) {
            writeShdr(out, shstrtab.offsets[".debug_abbrev"]!!, 1, 0L, 0L, dbgAbbrevOff.toLong(), dwarf.debugAbbrev.size.toLong(), 1L)
            writeShdr(out, shstrtab.offsets[".debug_info"]!!, 1, 0L, 0L, dbgInfoOff.toLong(), dwarf.debugInfo.size.toLong(), 1L)
            writeShdr(out, shstrtab.offsets[".debug_line"]!!, 1, 0L, 0L, dbgLineOff.toLong(), dwarf.debugLine.size.toLong(), 1L)
        }
        // Last: .shstrtab
        writeShdr(out, shstrtab.offsets[".shstrtab"]!!, 3, 0L, 0L, shstrOff.toLong(), shstrtab.bytes.size.toLong(), 1L)

        outputFile.parentFile?.mkdirs()
        outputFile.writeBytes(out.toByteArray())
    }

    private data class StrTab(val bytes: ByteArray, val offsets: Map<String, Int>)

    private fun buildShstrtab(includeDwarf: Boolean): StrTab {
        val out = ByteArrayOutputStream()
        val map = LinkedHashMap<String, Int>()
        out.write(0)
        val names = buildList {
            add(".text"); add(".rodata")
            if (includeDwarf) { add(".debug_abbrev"); add(".debug_info"); add(".debug_line") }
            add(".shstrtab")
        }
        for (n in names) {
            map[n] = out.size()
            out.write(n.toByteArray(Charsets.US_ASCII))
            out.write(0)
        }
        return StrTab(out.toByteArray(), map)
    }

    private fun writeShdr(out: ByteArrayOutputStream, name: Int, type: Int, flags: Long, addr: Long, off: Long, size: Long, align: Long) {
        writeU32(out, name); writeU32(out, type); writeU64(out, flags)
        writeU64(out, addr); writeU64(out, off); writeU64(out, size)
        writeU32(out, 0); writeU32(out, 0); writeU64(out, align); writeU64(out, 0L)
    }

    private fun align(v: Int, a: Int): Int = ((v + a - 1) / a) * a
    private fun writeZeros(out: ByteArrayOutputStream, n: Int) { repeat(maxOf(0, n)) { out.write(0) } }
    private fun writeU16(out: ByteArrayOutputStream, v: Int) { out.write(v and 0xFF); out.write((v ushr 8) and 0xFF) }
    private fun writeU32(out: ByteArrayOutputStream, v: Int) {
        out.write(v and 0xFF); out.write((v ushr 8) and 0xFF)
        out.write((v ushr 16) and 0xFF); out.write((v ushr 24) and 0xFF)
    }
    private fun writeU64(out: ByteArrayOutputStream, v: Long) {
        for (i in 0 until 8) out.write(((v ushr (i * 8)) and 0xFF).toInt())
    }
    private fun patchI32(buf: ByteArray, offset: Int, v: Int) {
        buf[offset] = (v and 0xFF).toByte(); buf[offset + 1] = ((v ushr 8) and 0xFF).toByte()
        buf[offset + 2] = ((v ushr 16) and 0xFF).toByte(); buf[offset + 3] = ((v ushr 24) and 0xFF).toByte()
    }
}
