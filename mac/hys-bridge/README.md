# hys-bridge

Mac helper for the demo: plays a walkthrough recording through AVAudioEngine (muted unless `--audible`), feeds the audio in real time to Apple's on-device `SpeechAnalyzer` + `SpeechTranscriber` (en_US) and sends the results over WebSocket on `ws://127.0.0.1:<port>`. The iOS app in the simulator connects to it as its "Live (Mac speech bridge)" input.

```bash
cd mac/hys-bridge && swift build -c release
.build/release/hys-bridge <audio-file> [--port 47800] [--wait-client] [--audible] [--lead 2]
```

Messages (JSON text frames; read the kind from `type` only — volatile results also carry an `end` key):

- `{"type":"start","duration":s,"wall":s}`
- `{"type":"volatile"|"final","text":"…","start":s,"end":s,"seq":n,"wall":s}`
- `{"type":"end","wall":s}`, followed by a WebSocket close frame.
