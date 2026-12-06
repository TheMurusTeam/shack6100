# SSTVOCRLib

The SSTV callsign reading of the 1KO125 firmware (TheMurusTeam/x6100_gui,
branch 1ko125, `src/sstv/sstv_ocr.c`, commit d50a86b), by Hany El Imam,
LGPL 2.1 or later: a detector network finds the lines of text on a received
picture, a reader network reads them, plain rules pick the callsigns
(networks and rules of TheMurusTeam/sstv-callsign-ml).

A **derived copy** for Shack 6100: the firmware's file stays as it is.
Added at the end of `sstv_ocr.c`, nothing else changed: `found` in the
result, every callsign found (variants included), the surest first, the
operator's own left out (the radio gives only the suggestions).
`sstv_ocr_access.c`: the result's fields for Swift.

(Apple Vision was tried against it on received pictures, 2026-12-03: it
never found a callsign the networks missed, so it is not used.)

Its files, in the app's resources: `sstv_ocr.bin` (the networks, written by
`export_radio.py` of sstv-callsign-ml) and `cty.dat` (the country prefixes
of AD1C, country-files.com, as in the firmware's `third-party/cty`).
