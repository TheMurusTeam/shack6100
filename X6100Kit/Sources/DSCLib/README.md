# DSCLib

The DSC (Digital Selective Calling, ITU-R M.493) receiver of the 1KO125
firmware (TheMurusTeam/x6100_gui, branch 1ko125, `src/dsc/`, commit f9a6a6a),
by Hany El Imam, LGPL 2.1 or later:

- `dsc_decoder.c`: the demodulator and decoder (100 Bd, 170 Hz FSK, tones
  around an audio centre of 1000 Hz), DX/RX merging, error check;
- `dsc_format.c`, `dsc_mid.c`: what a call says (fields, one-line summary,
  plain-language meaning), countries of the MIDs;
- `dsc_ships.c`: the ship names database (`dsc_ships.bin`, from
  TheMurusTeam/dsc_db, GPL 3.0 or later; its sources in the firmware's
  `README-dsc.md`).

One change, marked "X6100Kit": `dsc_ships_set_path` gives the database file
(the app's copy) before the firmware's places.
