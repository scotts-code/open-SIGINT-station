-- open-SIGINT-station
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Wireshark dissector for frames exported from the Bits window
-- (Export Bits as pcap in the Bits window). The pcap uses link type USER0 (147); each
-- packet is a 32-byte header followed by the frame's bits, packed most
-- significant bit first. See Docs/wireshark-export.md.
--
-- Install: copy this file into Wireshark's personal Lua plugins folder
-- (Help > About Wireshark > Folders > Personal Lua Plugins) and restart.

local proto = Proto("oss_bits", "open-SIGINT-station bits")

local modulations = { [0] = "unknown", [1] = "OOK", [2] = "ASK", [3] = "2-FSK", [4] = "BPSK" }

local f_magic = ProtoField.string("oss_bits.magic", "Magic")
local f_version = ProtoField.uint8("oss_bits.version", "Version")
local f_modulation = ProtoField.uint8("oss_bits.modulation", "Modulation", base.DEC, modulations)
local f_header = ProtoField.uint16("oss_bits.header_length", "Header length")
local f_center = ProtoField.double("oss_bits.center_hz", "Center frequency (Hz)")
local f_rate = ProtoField.float("oss_bits.chip_rate", "Chip rate (chips/s)")
local f_count = ProtoField.uint32("oss_bits.bit_count", "Bit count")
local f_index = ProtoField.uint32("oss_bits.frame_index", "Frame index")
local f_errors = ProtoField.uint16("oss_bits.code_errors", "Line code errors")
local f_bits = ProtoField.bytes("oss_bits.bits", "Bits")
local f_text = ProtoField.string("oss_bits.bit_string", "Bit string")

proto.fields = { f_magic, f_version, f_modulation, f_header, f_center, f_rate, f_count, f_index, f_errors, f_bits, f_text }

function proto.dissector(buffer, pinfo, tree)
    if buffer:len() < 32 or buffer(0, 4):string() ~= "OSSB" then return 0 end
    pinfo.cols.protocol = "OSS bits"
    local header = buffer(6, 2):le_uint()
    local count = buffer(20, 4):le_uint()
    local subtree = tree:add(proto, buffer(), "open-SIGINT-station bits")
    subtree:add(f_magic, buffer(0, 4))
    subtree:add(f_version, buffer(4, 1))
    subtree:add(f_modulation, buffer(5, 1))
    subtree:add_le(f_header, buffer(6, 2))
    subtree:add_le(f_center, buffer(8, 8))
    subtree:add_le(f_rate, buffer(16, 4))
    subtree:add_le(f_count, buffer(20, 4))
    subtree:add_le(f_index, buffer(24, 4))
    subtree:add_le(f_errors, buffer(28, 2))
    if buffer:len() > header then
        local payload = buffer(header)
        subtree:add(f_bits, payload)
        local text = {}
        for i = 0, count - 1 do
            local byte = payload(math.floor(i / 8), 1):uint()
            text[#text + 1] = (bit.band(byte, bit.lshift(1, 7 - (i % 8))) ~= 0) and "1" or "0"
        end
        subtree:add(f_text, payload, table.concat(text))
        pinfo.cols.info = string.format("%d bits: %s", count, tostring(payload:bytes()))
    end
    return buffer:len()
end

local encap = (wtap_encaps and wtap_encaps.USER0) or wtap.USER0
DissectorTable.get("wtap_encap"):add(encap, proto)
