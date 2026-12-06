# Cue Formatter for AIOStreams

Cue uses **Raw** source cards by default so any AIOStreams or standalone add-on formatter displays cleanly as authored.

If you switch **Settings → Playback → Source Cards** to **Styled**, Cue recommends pasting the custom templates below into AIOStreams (**Formatter → Custom**). You can also get both templates with one-tap copy on your phone right from **Settings → Playback → AIOStreams Formatter**.

## Why this formatter

- Puts exact playable stream size (`stream.size`) first without folder/pack totals
- Emits clear cache markers (`⚡` / `⏳`), quality, resolution, HDR/video encode, audio codec/channels, languages, addon name, debrid tag, release group, and editions in predictable positions
- Stays compact and easy to scan in Nuvio Mobile, Nuvio Desktop, and Stremio alongside Cue

## Name Template

```text
{service.cached::istrue["⚡ "||""]}{service.cached::isfalse["⏳ "||""]}{stream.resolution::replace('2160p','4K')}{stream.quality::exists[" · {stream.quality}"||""]}
```

## Description Template

```text
{stream.size::>0["{stream.size::bytes}"||""]}{stream.bitrate::>0[" · {stream.bitrate::sbitrate}"||""]}
{stream.visualTags::exists["{stream.visualTags::join(' · ')} "||""]}{stream.encode::exists["{stream.encode}"||""]}
{stream.audioTags::exists["{stream.audioTags::join(' ')} "||""]}{stream.audioChannels::exists["{stream.audioChannels::join(' ')}"||""]}
{stream.languages::exists["{stream.languages::join(', ')}"||""]}
{addon.name}{service.shortName::exists[" · {service.shortName}"||""]}{stream.releaseGroup::exists[" · {stream.releaseGroup}"||""]}{stream.editions::exists[" · {stream.editions::join(' · ')}"||""]}
```

## Example Output

```text
⚡ 4K · Bluray Remux
58.4 GB · 64 Mbps
DV · HDR10+ HEVC
TrueHD Atmos 7.1
English, German
Torrentio · RD · FraMeSToR · Extended
```
