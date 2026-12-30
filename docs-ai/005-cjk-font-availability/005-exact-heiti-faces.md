# 005.005 — Preserve weight when only one Heiti face is installed

`STHeiti` is both a family name and the PostScript name of its heavier face.
On macOS 27.3.1 with only `STXihei` installed, even a Core Text descriptor
requiring the name attribute returned `STXihei` for `STHeiti`. Strong text
lost its weight. Songti SC also lost its baseline correction because the
returned name differed from the requested face.

Keep family matching for user-selected families. For a specific CJK face,
check the returned PostScript name. If the requested face is missing, try
`STHeitiSC-Light` for `STXihei` or `STHeitiSC-Medium` for `STHeiti`. Keep
the baseline correction tied to the original face. If the alternate name
also fails to match exactly, use the usual family and trait fallback.

On the iOS 27.3 simulator the SC names returned PingFang Light and Medium.
Requesting the original names through Apple's on-demand API made both
original faces available in that process. Keep those names in the app's
font catalog and keep requesting downloaded faces on relaunch. Do not cache
failed matches or download fonts from the renderer.

On the Mac, downloading Apple's separate `STHeiti` asset restored the exact
face in a fresh process. The macOS reference tests still require the original
faces. Exercise partial availability separately so an installed font cannot
hide the substitution bug.
