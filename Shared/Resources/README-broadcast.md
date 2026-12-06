# broadcast.csv

The shortwave broadcast schedule behind the station names (PHONE, the
orange line above the spectrum; CHANNELS, the name a new channel gets): the
1KO125 firmware's file (`rootfs/usr/share/x6100/broadcast.csv`, see its
`README-broadcast.md`).

Source: the **EiBi shortwave schedule** by Eike Bierwirth,
https://www.eibispace.de/ (the CSV database, `sked-<season>.csv`, converted
from Latin-1 to UTF-8 with Unix line ends). This copy is season **B26**
(winter 2026/27, 25 October 2026 to 28 March 2027).

Terms of use, from EiBi's README.TXT: "All my frequency lists are free of
cost, and any person is absolutely free to download, use, copy, or
distribute these files or to use them within third-party software."

A newer season (or your own list in the same format) can be put in
`~/Library/Application Support/X6100/broadcast.csv`: when that file is
there it is read instead of this one.

# default_channels.json

The channels the app starts with (the CHANNELS sheet) when
`~/Library/Application Support/X6100/channels.json` does not exist yet: the
author's list from his radio, in the radio's format (`/mnt/channels.json`).
