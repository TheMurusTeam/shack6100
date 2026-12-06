# NAVTEXLib

The NAVTEX / SITOR-B receiver of the 1KO125 firmware (TheMurusTeam/x6100_gui,
branch 1ko125, `src/navtex/`, commit 3ac700f), by Hany El Imam, LGPL 2.1 or
later, unchanged (one addition, `x6100kit_access.c`: pointers to the
bulletin's text and qualities, too long for Swift to import):

- `sitorb.c`: the SITOR-B (ITU-R M.625 FEC mode B) receiver, 100 Bd,
  170 Hz shift, tones around an audio centre (1000 Hz), any sample rate from
  8000 Hz; every character with its reliability (clean, from the repeated
  copy, guessed, lost);
- `bulletin.c`: the bulletin assembler (ZCZC B1B2B3B4 … NNNN, damaged
  headers and ends, plain SITOR-B messages), merging of copies received
  again, quality, summary lines, positions and digits put back, the
  bulletin files (`NAVTEX-BULLETIN 1`, the same as on the radio's SD card,
  /mnt/navtex/bul-*.txt).

`decoder.h` only gives the quality codes (`NAVTEX_Q_*`, `NAVTEX_EV_*`); the
firmware's `decoder.c` (a 12000 Hz wrapper) is not needed.
