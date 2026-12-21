package blume.backend

import java.io.ByteArrayOutputStream
import java.io.File

/**
 * Blume-Native Mach-O 64-bit Linker & Object Writer.
 * Targets macOS ARM64 & x86_64 with documented `/usr/lib/libSystem.B.dylib` binary interface
 * (zero Clang, zero C compiler, zero C headers).
 */
object MachOLinker {
    private const val MH_MAGIC_64 = 0xFEEDFACF.toInt()
    private const val CPU_TYPE_X86_64 = 0x01000007
    private const val CPU_TYPE_ARM64 = 0x0100000C
    private const val PAGE_SIZE = 0x4000 // 16KB Apple Silicon alignment

    fun linkExecutable(obj: AssembledObject, outputFile: File) {
        val code = obj.code
        val rodata = if (obj.rodata.isEmpty()) byteArrayOf(0) else obj.rodata
        val isArm64 = (obj.arch == TargetArch.ARM64)

        val textFileOff = PAGE_SIZE
        val rodataFileOff = textFileOff + align(code.size, 16)
        val segFileSize = align(rodataFileOff + rodata.size, PAGE_SIZE)

        // Load Commands:
        // 1. LC_SEGMENT_64 (__PAGEZERO) = 72 bytes
        // 2. LC_SEGMENT_64 (__TEXT with __text & __cstring sections) = 72 + 2*80 = 232 bytes
        // 3. LC_MAIN (entry point) = 24 bytes
        // 4. LC_LOAD_DYLIB (/usr/lib/libSystem.B.dylib) = 56 bytes
        val dylibPath = "/usr/lib/libSystem.B.dylib\u0000".toByteArray(Charsets.US_ASCII)
        val dylibCmdSize = align(24 + dylibPath.size, 8)
        val totalCmdsSize = 72 + (72 + 160) + 24 + dylibCmdSize

        val out = ByteArrayOutputStream()

        // --- Mach-O 64-bit Header (32 bytes) ---
        writeU32(out, MH_MAGIC_64)
        writeU32(out, if (isArm64) CPU_TYPE_ARM64 else CPU_TYPE_X86_64)
        writeU32(out, if (isArm64) 0 else 3) // CPU_SUBTYPE_ALL / X86_64_ALL
        writeU32(out, 2) // MH_EXECUTE
        writeU32(out, 4) // ncmds
        writeU32(out, totalCmdsSize)
        writeU32(out, 0x00200085) // MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL | MH_PIE
        writeU32(out, 0) // reserved

        // --- LC_SEGMENT_64 __PAGEZERO ---
        writeU32(out, 0x19) // LC_SEGMENT_64
        writeU32(out, 72)
        writeFixedStr(out, "__PAGEZERO", 16)
        writeU64(out, 0L)
        writeU64(out, 0x100000000L)
        writeU64(out, 0L); writeU64(out, 0L)
        writeU32(out, 0); writeU32(out, 0); writeU32(out, 0); writeU32(out, 0)

        // --- LC_SEGMENT_64 __TEXT ---
        val textVmBase = 0x100000000L
        writeU32(out, 0x19)
        writeU32(out, 72 + 160)
        writeFixedStr(out, "__TEXT", 16)
        writeU64(out, textVmBase)
        writeU64(out, segFileSize.toLong())
        writeU64(out, 0L)
        writeU64(out, segFileSize.toLong())
        writeU32(out, 5); writeU32(out, 5) // VM_PROT_READ | VM_PROT_EXECUTE
        writeU32(out, 2) // nsects (__text, __cstring)
        writeU32(out, 0)

        // Section __text (80 bytes)
        writeFixedStr(out, "__text", 16)
        writeFixedStr(out, "__TEXT", 16)
        writeU64(out, textVmBase + textFileOff)
        writeU64(out, code.size.toLong())
        writeU32(out, textFileOff)
        writeU32(out, 2) // align 2^2 = 4
        writeU32(out, 0); writeU32(out, 0)
        writeU32(out, 0x80000400.toInt()) // S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS
        writeU32(out, 0); writeU32(out, 0); writeU32(out, 0)

        // Section __cstring (80 bytes)
        writeFixedStr(out, "__cstring", 16)
        writeFixedStr(out, "__TEXT", 16)
        writeU64(out, textVmBase + rodataFileOff)
        writeU64(out, rodata.size.toLong())
        writeU32(out, rodataFileOff)
        writeU32(out, 0)
        writeU32(out, 0); writeU32(out, 0)
        writeU32(out, 2) // S_CSTRING_LITERALS
        writeU32(out, 0); writeU32(out, 0); writeU32(out, 0)

        // --- LC_MAIN (24 bytes) ---
        writeU32(out, 0x80000028.toInt())
        writeU32(out, 24)
        writeU64(out, textFileOff.toLong()) // entryoff
        writeU64(out, 0L) // stacksize

        // --- LC_LOAD_DYLIB /usr/lib/libSystem.B.dylib ---
        writeU32(out, 0x0C) // LC_LOAD_DYLIB
        writeU32(out, dylibCmdSize)
        writeU32(out, 24) // name offset
        writeU32(out, 2)  // timestamp
        writeU32(out, 0x05200000) // current_version
        writeU32(out, 0x00010000) // compat_version
        out.write(dylibPath)
        writeZeros(out, dylibCmdSize - 24 - dylibPath.size)

        // Pad to textFileOff & write sections
        writeZeros(out, textFileOff - out.size())
        out.write(code)
        writeZeros(out, rodataFileOff - out.size())
        out.write(rodata)
        writeZeros(out, segFileSize - out.size())

        outputFile.parentFile?.mkdirs()
        outputFile.writeBytes(out.toByteArray())
    }

    private fun align(v: Int, a: Int): Int = ((v + a - 1) / a) * a
    private fun writeZeros(out: ByteArrayOutputStream, n: Int) { repeat(maxOf(0, n)) { out.write(0) } }
    private fun writeFixedStr(out: ByteArrayOutputStream, s: String, len: Int) {
        val b = s.toByteArray(Charsets.US_ASCII)
        for (i in 0 until len) out.write(if (i < b.size) b[i].toInt() else 0)
    }
    private fun writeU32(out: ByteArrayOutputStream, v: Int) {
        out.write(v and 0xFF); out.write((v ushr 8) and 0xFF)
        out.write((v ushr 16) and 0xFF); out.write((v ushr 24) and 0xFF)
    }
    private fun writeU64(out: ByteArrayOutputStream, v: Long) {
        for (i in 0 until 8) out.write(((v ushr (i * 8)) and 0xFF).toInt())
    }
}
