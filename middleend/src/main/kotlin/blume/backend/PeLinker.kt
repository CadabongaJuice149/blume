package blume.backend

import java.io.ByteArrayOutputStream
import java.io.File

/**
 * Blume-Native Windows PE32+ (.exe) Linker & Object Writer.
 * Links assembled x86_64 machine code directly into a standalone Windows 64-bit executable
 * importing ONLY `kernel32.dll` (zero C compiler, zero MSVC/lld linker, zero libc!).
 */
object PeLinker {
    private const val IMAGE_BASE = 0x0000000140000000L
    private const val SECT_ALIGN = 0x1000
    private const val FILE_ALIGN = 0x0200
    private const val HEADERS_SIZE = 0x0400

    fun linkExecutable(obj: AssembledObject, outputFile: File, emitDwarfSidecar: Boolean = false, guiSubsystem: Boolean = false) {
        val code = obj.code.copyOf()
        val rodata = if (obj.rodata.isEmpty()) byteArrayOf(0) else obj.rodata

        // 1. Compute section RVAs and file offsets
        val textRva = SECT_ALIGN // 0x1000
        val textRawSize = align(code.size, FILE_ALIGN)
        val textVirtSize = maxOf(code.size, 1)

        val rdataRva = textRva + align(textVirtSize, SECT_ALIGN)
        val rdataRawSize = align(rodata.size, FILE_ALIGN)
        val rdataVirtSize = maxOf(rodata.size, 1)

        val idataRva = rdataRva + align(rdataVirtSize, SECT_ALIGN)

        // 2. Build .idata (Import Directory Table + ILT + IAT + Hint/Name table for kernel32.dll)
        val imports = obj.imports
        val idataBuild = buildIdataSection(idataRva, imports)
        val idataBytes = idataBuild.bytes
        val idataRawSize = align(idataBytes.size, FILE_ALIGN)
        val idataVirtSize = maxOf(idataBytes.size, 1)

        val sizeOfImage = idataRva + align(idataVirtSize, SECT_ALIGN)

        // 3. Patch RIP-relative relocations in .text for .rdata strings and kernel32.dll IAT slots
        for (rel in obj.relocs) {
            val nextIpRva = textRva + rel.nextIpOffset
            when (rel.kind) {
                RelocKind.RIP32_RODATA -> {
                    val roOff = obj.rodataOffsets[rel.symbol] ?: 0
                    val targetRva = rdataRva + roOff
                    patchI32(code, rel.patchOffset, targetRva - nextIpRva)
                }
                RelocKind.RIP32_IAT -> {
                    val iatSlotRva = idataBuild.iatSlotRvas[rel.symbol]
                        ?: error("PE Linker: unresolved kernel32 import '${rel.symbol}'")
                    patchI32(code, rel.patchOffset, iatSlotRva - nextIpRva)
                }
                else -> {}
            }
        }

        // 4. Emit PE32+ Headers + Sections
        val pe = ByteArrayOutputStream()

        // --- DOS Header (0x00..0x7F) ---
        pe.write('M'.code); pe.write('Z'.code)
        writeZeros(pe, 0x3C - 2)
        writeU32(pe, 0x80) // e_lfanew = 0x80
        writeZeros(pe, 0x80 - 0x40)

        // --- PE Signature (0x80..0x83) ---
        pe.write('P'.code); pe.write('E'.code); pe.write(0); pe.write(0)

        // --- COFF File Header (20 bytes: 0x84..0x97) ---
        writeU16(pe, 0x8664) // Machine: AMD64
        writeU16(pe, 3)      // NumberOfSections: .text, .rdata, .idata
        writeU32(pe, 0)      // TimeDateStamp
        writeU32(pe, 0)      // PointerToSymbolTable
        writeU32(pe, 0)      // NumberOfSymbols
        writeU16(pe, 0xF0)   // SizeOfOptionalHeader (240 bytes)
        writeU16(pe, 0x0022) // Characteristics: EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE

        // --- Optional Header PE32+ (240 bytes: 0x98..0x187) ---
        writeU16(pe, 0x020B) // Magic: PE32+
        pe.write(1); pe.write(0) // Linker version 1.0
        writeU32(pe, textRawSize)
        writeU32(pe, rdataRawSize + idataRawSize)
        writeU32(pe, 0) // SizeOfUninitializedData
        writeU32(pe, textRva) // AddressOfEntryPoint (_blume_start at offset 0 of .text)
        writeU32(pe, textRva) // BaseOfCode
        writeU64(pe, IMAGE_BASE)
        writeU32(pe, SECT_ALIGN)
        writeU32(pe, FILE_ALIGN)
        writeU16(pe, 6); writeU16(pe, 0) // OS version 6.0
        writeU16(pe, 0); writeU16(pe, 0) // Image version
        writeU16(pe, 6); writeU16(pe, 0) // Subsystem version 6.0
        writeU32(pe, 0) // Win32VersionValue
        writeU32(pe, sizeOfImage)
        writeU32(pe, HEADERS_SIZE)
        writeU32(pe, 0) // CheckSum
        writeU16(pe, if (guiSubsystem) 2 else 3) // Subsystem: 2 = WINDOWS_GUI, 3 = WINDOWS_CUI (Console)
        writeU16(pe, 0x0100) // DllCharacteristics: NX_COMPAT
        writeU64(pe, 0x100000L) // SizeOfStackReserve
        writeU64(pe, 0x10000L)  // SizeOfStackCommit
        writeU64(pe, 0x100000L) // SizeOfHeapReserve
        writeU64(pe, 0x10000L)  // SizeOfHeapCommit
        writeU32(pe, 0) // LoaderFlags
        writeU32(pe, 16) // NumberOfRvaAndSizes

        // Data Directories (16 * 8 = 128 bytes)
        for (dirIdx in 0 until 16) {
            when (dirIdx) {
                1 -> { writeU32(pe, idataRva); writeU32(pe, 40) } // Import Directory Table
                12 -> { writeU32(pe, idataBuild.iatRva); writeU32(pe, idataBuild.iatSize) } // IAT
                else -> { writeU32(pe, 0); writeU32(pe, 0) }
            }
        }

        // --- Section Headers (3 * 40 = 120 bytes) ---
        val textFileOff = HEADERS_SIZE
        val rdataFileOff = textFileOff + textRawSize
        val idataFileOff = rdataFileOff + rdataRawSize

        writeSectionHeader(pe, ".text", textVirtSize, textRva, textRawSize, textFileOff, 0x60000020)
        writeSectionHeader(pe, ".rdata", rdataVirtSize, rdataRva, rdataRawSize, rdataFileOff, 0x40000040)
        writeSectionHeader(pe, ".idata", idataVirtSize, idataRva, idataRawSize, idataFileOff, 0xC0000040.toInt())

        // Pad headers to HEADERS_SIZE (0x400)
        writeZeros(pe, HEADERS_SIZE - pe.size())

        // --- Section Data ---
        pe.write(code)
        writeZeros(pe, textRawSize - code.size)

        pe.write(rodata)
        writeZeros(pe, rdataRawSize - rodata.size)

        pe.write(idataBytes)
        writeZeros(pe, idataRawSize - idataBytes.size)

        outputFile.parentFile?.mkdirs()
        outputFile.writeBytes(pe.toByteArray())

        if (emitDwarfSidecar) {
            val dwarf = DwarfWriter.emit(outputFile.name, IMAGE_BASE + textRva, code.size, obj.fnDebugInfo)
            val dFile = File(outputFile.parentFile, outputFile.nameWithoutExtension + ".dwarf")
            val combined = ByteArrayOutputStream()
            combined.write("BLUME_DWARF4".toByteArray(Charsets.UTF_8))
            writeU32(combined, dwarf.debugAbbrev.size); combined.write(dwarf.debugAbbrev)
            writeU32(combined, dwarf.debugInfo.size); combined.write(dwarf.debugInfo)
            writeU32(combined, dwarf.debugLine.size); combined.write(dwarf.debugLine)
            dFile.writeBytes(combined.toByteArray())
        }
    }

    private data class IdataLayout(
        val bytes: ByteArray,
        val iatRva: Int,
        val iatSize: Int,
        val iatSlotRvas: Map<String, Int>
    )

    private fun buildIdataSection(idataRva: Int, imports: List<String>): IdataLayout {
        val n = imports.size
        val descSize = 40 // 2 IMAGE_IMPORT_DESCRIPTORs (kernel32.dll + null terminator)
        val tableSize = (n + 1) * 8
        val iltOff = descSize
        val iatOff = iltOff + tableSize
        val dllNameOff = iatOff + tableSize
        val dllNameBytes = "kernel32.dll\u0000".toByteArray(Charsets.US_ASCII)
        var cursor = align(dllNameOff + dllNameBytes.size, 2)

        val hintNameOffs = mutableListOf<Int>()
        val hintNameChunks = mutableListOf<ByteArray>()
        for (imp in imports) {
            hintNameOffs.add(cursor)
            val chunk = ByteArrayOutputStream()
            writeU16(chunk, 0) // Hint = 0
            chunk.write(imp.toByteArray(Charsets.US_ASCII))
            chunk.write(0)
            if (chunk.size() % 2 != 0) chunk.write(0)
            val arr = chunk.toByteArray()
            hintNameChunks.add(arr)
            cursor += arr.size
        }

        val out = ByteArrayOutputStream()
        // Descriptor 0 (kernel32.dll)
        writeU32(out, idataRva + iltOff)     // OriginalFirstThunk (ILT)
        writeU32(out, 0)                     // TimeDateStamp
        writeU32(out, 0)                     // ForwarderChain
        writeU32(out, idataRva + dllNameOff) // Name
        writeU32(out, idataRva + iatOff)     // FirstThunk (IAT)
        // Descriptor 1 (null terminator)
        writeZeros(out, 20)

        // ILT (OriginalFirstThunk)
        for (off in hintNameOffs) writeU64(out, (idataRva + off).toLong())
        writeU64(out, 0L)

        // IAT (FirstThunk)
        val iatSlotRvas = LinkedHashMap<String, Int>()
        for ((idx, off) in hintNameOffs.withIndex()) {
            iatSlotRvas[imports[idx]] = idataRva + iatOff + idx * 8
            writeU64(out, (idataRva + off).toLong())
        }
        writeU64(out, 0L)

        // DLL name
        out.write(dllNameBytes)
        if (out.size() < hintNameOffs.firstOrNull() ?: out.size()) {
            writeZeros(out, (hintNameOffs.firstOrNull() ?: out.size()) - out.size())
        }

        // Hint/Name entries
        for (chunk in hintNameChunks) out.write(chunk)

        return IdataLayout(out.toByteArray(), idataRva + iatOff, tableSize, iatSlotRvas)
    }

    private fun writeSectionHeader(
        out: ByteArrayOutputStream, name: String,
        virtSize: Int, virtAddr: Int, rawSize: Int, rawPtr: Int, chars: Int
    ) {
        val nb = name.toByteArray(Charsets.US_ASCII)
        for (i in 0 until 8) out.write(if (i < nb.size) nb[i].toInt() else 0)
        writeU32(out, virtSize)
        writeU32(out, virtAddr)
        writeU32(out, rawSize)
        writeU32(out, rawPtr)
        writeU32(out, 0) // PointerToRelocations
        writeU32(out, 0) // PointerToLinenumbers
        writeU16(out, 0) // NumberOfRelocations
        writeU16(out, 0) // NumberOfLinenumbers
        writeU32(out, chars)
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
