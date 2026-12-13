# Exporting to Wireshark

The app writes classic pcap files that [Wireshark](https://www.wireshark.org)
opens directly. The writer is `PcapWriter` in `SIGINTCore`.

## Wi-Fi captures

**File > Export Wi-Fi Capture for Wireshark…** takes one or more Wi-Fi
pcaps, such as the ones ESP32 Marauder writes to the Flipper Zero's SD card,
and writes one cleaned pcap:

* **Kept:** beacons and probe responses, the frames that describe networks
  (name, channel, security, vendor elements). Their bytes are copied
  unchanged, so Wireshark's own 802.11 dissector shows every field.
* **Left out by default:** probe requests. They carry the addresses of
  nearby phones and laptops and the network names those devices remember.
  Tick **Include probe requests** in the file dialog to keep them.
* **Never read or written:** data, control and every other frame. Wi-Fi
  payloads are identification only (requirement N-12).

Several captures are merged in time order. They must share a link type: raw
802.11 (105, what Marauder writes) or radiotap (127, which adds signal
strength and channel per frame).

Marauder stamps packets with seconds since the board started, which
Wireshark would show as January 1970. When every time in the files is that
small, the export shifts the times so the last packet falls at the newest
file's modification time, which is when the board stopped writing. The
alert after the export says when it did this.

In code, `WiFiPcapExport.export(_:options:)` in `SIGINTFlipper` does the
work. It can also keep only chosen access points (`Options.networks`), with
the probe requests sent to their network names.

Useful Wireshark display filters for these files:

| Filter | Shows |
|---|---|
| `wlan.fc.type_subtype == 8` | Beacons |
| `wlan.fc.type_subtype == 5` | Probe responses |
| `wlan.fc.type_subtype == 4` | Probe requests (if kept) |
| `wlan.ssid == "name"` | One network by name |
| `wlan.rsn.akms.type == 8` | WPA3 (SAE) networks |

Exports go wherever you save them. Like recordings, they describe the place
they were made, so keep them out of the repository
([CONTRIBUTING.md](../CONTRIBUTING.md), "Privacy").
