# Phase 0 checks (from the product plan)

Phase 1 starts once both gates pass.

## Gate 1: PiP lyrics window passes TestFlight review

Picture in Picture for non-video content is the riskiest iPhone piece. Upload the first build to
TestFlight with external testing turned on (that triggers Beta App Review) and note the outcome.
If it's rejected, the Live Activity and the Safari overlay are the fallbacks.

## Gate 2: alignment works on 20 test songs

Play each song from a speaker about 1 m from the phone, with community lyrics turned on.
"Pass" means the highlighted line is within one line of the singer for 90% of the song.

| # | Language | Type of version to test | Pass? | Notes |
|---|---|---|---|---|
| 1-4 | Urdu | Album, Coke Studio live, radio edit, 15 s Reel | | |
| 5-8 | Hindi | Album, sped-up TikTok edit, slowed + reverb, remix | | |
| 9-12 | Spanish | Album, radio edit, live, cover | | |
| 13-16 | Arabic | Album, live, shortened edit, mashup | | |
| 17-19 | Farsi | Album, live, edit | | |
| 20 | Any | Song with no lyrics online (should switch to "from audio") | | |

Record for each: time to first line, whether jumps were followed, and whether a mismatched
version correctly switched to "from audio".
