---
name: Bug Report
about: Report an issue with the CoreMIDI driver or VirtualDJ mapping
title: "[Bug] "
labels: bug
---

### Environment
- **macOS version**: (e.g., macOS 15.8.3)
- **Mac architecture**: (Apple Silicon `arm64` / Intel `x86_64`)
- **DJ / DAW software & version**: (e.g., VirtualDJ 2025, djay Pro 5.x)
- **Driver version / install method**: (e.g., v1.0.0 release zip or built from source)

### Description
What happened vs. what you expected?

### Diagnostics
Please attach the output of:

```bash
./build/inspect_midi
```

And if relevant, any lines from:

```bash
log stream --info --predicate 'subsystem == "io.github.m0nst3rkill.hercules-djcontrol-mp3"'
```
