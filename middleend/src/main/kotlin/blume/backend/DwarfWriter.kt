package blume.backend

import java.io.ByteArrayOutputStream

/**
 * DWARF v4 Debug Info Writer for Blume Debugger & Native Toolchains.
 * Produces binary `.debug_abbrev`, `.debug_info`, and `.debug_line` sections
 * mapping native code addresses back to `.blume` source lines and function symbols.
 */
data class DwarfSections(
    val debugAbbrev: ByteArray,
    val debugInfo: ByteArray,
    val debugLine: ByteArray
)

object DwarfWriter {
    fun emit(
        sourceFile: String,
        codeBaseAddr: Long,
        codeSize: Int,
        fnOffsets: Map<String, Pair<Int, Int>> // fnName -> (codeOffset, sourceLine)
    ): DwarfSections {
        val abbrev = buildAbbrev()
        val info = buildInfo(sourceFile, codeBaseAddr, codeSize, fnOffsets)
        val line = buildLine(sourceFile, codeBaseAddr, fnOffsets)
        return DwarfSections(abbrev, info, line)
    }

    private fun buildAbbrev(): ByteArray {
        val out = ByteArrayOutputStream()
        // Abbrev 1: DW_TAG_compile_unit (0x11), DW_CHILDREN_yes (1)
        out.write(0x01); out.write(0x11); out.write(0x01)
        // DW_AT_producer (0x25) DW_FORM_string (0x08)
        out.write(0x25); out.write(0x08)
        // DW_AT_name (0x03) DW_FORM_string (0x08)
        out.write(0x03); out.write(0x08)
        // DW_AT_low_pc (0x11) DW_FORM_addr (0x01)
        out.write(0x11); out.write(0x01)
        // DW_AT_high_pc (0x12) DW_FORM_data4 (0x06)
        out.write(0x12); out.write(0x06)
        out.write(0x00); out.write(0x00) // end attrs

        // Abbrev 2: DW_TAG_subprogram (0x2e), DW_CHILDREN_no (0)
        out.write(0x02); out.write(0x2E); out.write(0x00)
        // DW_AT_name (0x03) DW_FORM_string (0x08)
        out.write(0x03); out.write(0x08)
        // DW_AT_decl_line (0x3b) DW_FORM_data4 (0x06)
        out.write(0x3B); out.write(0x06)
        // DW_AT_low_pc (0x11) DW_FORM_addr (0x01)
        out.write(0x11); out.write(0x01)
        out.write(0x00); out.write(0x00)

        out.write(0x00) // end abbrev table
        return out.toByteArray()
    }

    private fun buildInfo(
        sourceFile: String,
        codeBaseAddr: Long,
        codeSize: Int,
        fnOffsets: Map<String, Pair<Int, Int>>
    ): ByteArray {
        val body = ByteArrayOutputStream()
        writeU16(body, 4) // DWARF version 4
        writeU32(body, 0) // debug_abbrev_offset
        body.write(8)     // address_size = 8 (64-bit)

        // CU DIE (abbrev 1)
        body.write(1)
        writeCStr(body, "Blume Native Compiler (C-free)")
        writeCStr(body, sourceFile)
        writeU64(body, codeBaseAddr)
        writeU32(body, codeSize)

        // Subprogram DIEs (abbrev 2)
        for ((fnName, pair) in fnOffsets) {
            body.write(2)
            writeCStr(body, fnName)
            writeU32(body, pair.second)
            writeU64(body, codeBaseAddr + pair.first.toLong())
        }
        body.write(0) // end CU children

        val bodyBytes = body.toByteArray()
        val out = ByteArrayOutputStream()
        writeU32(out, bodyBytes.size)
        out.write(bodyBytes)
        return out.toByteArray()
    }

    private fun buildLine(
        sourceFile: String,
        codeBaseAddr: Long,
        fnOffsets: Map<String, Pair<Int, Int>>
    ): ByteArray {
        val header = ByteArrayOutputStream()
        header.write(1) // minimum_instruction_length
        header.write(1) // maximum_operations_per_instruction
        header.write(1) // default_is_stmt
        header.write((-5) and 0xFF) // line_base
        header.write(14) // line_range
        header.write(13) // opcode_base
        // Standard opcode lengths (1..12)
        for (l in intArrayOf(0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1)) header.write(l)
        header.write(0) // include_directories empty
        writeCStr(header, sourceFile); header.write(0); header.write(0); header.write(0) // file entry
        header.write(0) // end file_names
        val headerBytes = header.toByteArray()

        val prog = ByteArrayOutputStream()
        var curLine = 1
        for ((_, pair) in fnOffsets.entries.sortedBy { it.value.first }) {
            // DW_LNE_set_address (extended opcode 2)
            prog.write(0); prog.write(9); prog.write(2)
            writeU64(prog, codeBaseAddr + pair.first.toLong())
            // DW_LNS_advance_line (opcode 3)
            val delta = pair.second - curLine
            curLine = pair.second
            prog.write(3); writeSLEB128(prog, delta)
            // DW_LNS_copy (opcode 1)
            prog.write(1)
        }
        // DW_LNE_end_sequence
        prog.write(0); prog.write(1); prog.write(1)
        val progBytes = prog.toByteArray()

        val body = ByteArrayOutputStream()
        writeU16(body, 4) // DWARF version 4
        writeU32(body, headerBytes.size)
        body.write(headerBytes)
        body.write(progBytes)
        val bodyBytes = body.toByteArray()

        val out = ByteArrayOutputStream()
        writeU32(out, bodyBytes.size)
        out.write(bodyBytes)
        return out.toByteArray()
    }

    private fun writeCStr(out: ByteArrayOutputStream, s: String) {
        out.write(s.toByteArray(Charsets.UTF_8))
        out.write(0)
    }

    private fun writeU16(out: ByteArrayOutputStream, v: Int) {
        out.write(v and 0xFF); out.write((v ushr 8) and 0xFF)
    }

    private fun writeU32(out: ByteArrayOutputStream, v: Int) {
        out.write(v and 0xFF); out.write((v ushr 8) and 0xFF)
        out.write((v ushr 16) and 0xFF); out.write((v ushr 24) and 0xFF)
    }

    private fun writeU64(out: ByteArrayOutputStream, v: Long) {
        for (i in 0 until 8) out.write(((v ushr (i * 8)) and 0xFF).toInt())
    }

    private fun writeSLEB128(out: ByteArrayOutputStream, value: Int) {
        var v = value
        var more = true
        while (more) {
            var byte = v and 0x7F
            v = v shr 7
            if ((v == 0 && (byte and 0x40) == 0) || (v == -1 && (byte and 0x40) != 0)) {
                more = false
            } else {
                byte = byte or 0x80
            }
            out.write(byte)
        }
    }
}
