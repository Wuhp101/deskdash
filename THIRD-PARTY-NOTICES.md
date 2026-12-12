# Third-party notices

deskdash itself is under the MIT license in [LICENSE](LICENSE). It also uses the following.

## DeskPad

`Sources/VirtualDisplay/DDVirtualDisplay.m` declares CoreGraphics' private virtual display classes as
DeskPad's `CGVirtualDisplayPrivate.h` does (written by Khaos Tian), trimmed to what deskdash uses.
DeskPad: https://github.com/Stengo/DeskPad

```
MIT License

Copyright (c) 2022 Bastian Andelefski

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Data

- Weather and place search: [Open-Meteo](https://open-meteo.com), whose data is under
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Weather data by Open-Meteo.com.
- Crypto prices (the dock screen, and crypto pairs in the widgets): Hyperliquid's public API.
- US stocks in the widgets: [Finnhub](https://finnhub.io), with each person's own free key. Finnhub's free plan is for
  personal use and its data is not to be shared with others: deskdash shows it only on the Mac of the person whose key
  it is, and sends it nowhere.
- Other market symbols in the widgets (Hong Kong, Taiwan, indexes): Yahoo Finance's chart endpoint, off unless the
  person turns it on, marked experimental. It is not an official, licensed API, Yahoo's terms do not allow this use,
  and it may stop working at any time.
- Market prices are for a glance, not for trading.

deskdash bundles none of these services' code; it only asks them for data while it runs.
