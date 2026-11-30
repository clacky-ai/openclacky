// Microphone capture split into utterance-sized segments by a simple VAD.
//
// Browsers only expose navigator.mediaDevices on a secure page (https:// or
// localhost), so callers check secure()/supported() before offering a mic
// feature and use the same check to explain the failure when it is missing.

(function () {
  const VAD_TICK_MS = 50;
  const VAD_MIN_RMS = 0.004;
  const VAD_NOISE_FACTOR = 3.0;
  const VAD_SILENCE_HOLD_MS = 600;
  const VAD_MIN_SPEECH_MS = 500;
  const VAD_MIN_SPEECH_TICKS = 8;
  const VAD_MAX_SEGMENT_MS = 30000;
  const MIN_AUDIO_BYTES = 2000;
  const WAV_SAMPLE_RATE = 16000;

  function secure() {
    if (window.isSecureContext) return true;
    const host = location.hostname;
    return host === "localhost" || host === "127.0.0.1" || host === "::1" || /\.localhost$/.test(host);
  }

  function supported() {
    return secure() &&
      !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia) &&
      typeof window.MediaRecorder !== "undefined";
  }

  function getSupportedMime() {
    if (typeof window.MediaRecorder === "undefined") return "";
    const types = ["audio/webm;codecs=opus", "audio/webm", "audio/ogg;codecs=opus", "audio/mp4"];
    for (let i = 0; i < types.length; i++) {
      if (MediaRecorder.isTypeSupported(types[i])) return types[i];
    }
    return "";
  }

  let transcodeCtx = null;

  // STT backends are happiest with 16 kHz mono PCM. Returns null when the
  // browser cannot decode the container — the caller then sends it as-is.
  async function toWav16k(blob) {
    try {
      if (!transcodeCtx) transcodeCtx = new (window.AudioContext || window.webkitAudioContext)();
      const decoded = await transcodeCtx.decodeAudioData(await blob.arrayBuffer());
      const frames = Math.ceil(decoded.duration * WAV_SAMPLE_RATE);
      if (!frames) return null;

      const offline = new OfflineAudioContext(1, frames, WAV_SAMPLE_RATE);
      const source = offline.createBufferSource();
      source.buffer = decoded;
      source.connect(offline.destination);
      source.start();
      const pcm = (await offline.startRendering()).getChannelData(0);

      const buffer = new ArrayBuffer(44 + pcm.length * 2);
      const view = new DataView(buffer);
      const tag = (offset, str) => {
        for (let i = 0; i < str.length; i++) view.setUint8(offset + i, str.charCodeAt(i));
      };
      tag(0, "RIFF");
      view.setUint32(4, 36 + pcm.length * 2, true);
      tag(8, "WAVE");
      tag(12, "fmt ");
      view.setUint32(16, 16, true);
      view.setUint16(20, 1, true);
      view.setUint16(22, 1, true);
      view.setUint32(24, WAV_SAMPLE_RATE, true);
      view.setUint32(28, WAV_SAMPLE_RATE * 2, true);
      view.setUint16(32, 2, true);
      view.setUint16(34, 16, true);
      tag(36, "data");
      view.setUint32(40, pcm.length * 2, true);
      for (let i = 0, offset = 44; i < pcm.length; i++, offset += 2) {
        const s = Math.max(-1, Math.min(1, pcm[i]));
        view.setInt16(offset, s < 0 ? s * 0x8000 : s * 0x7fff, true);
      }
      return new Blob([buffer], { type: "audio/wav" });
    } catch (err) {
      console.warn("[audio-recorder] wav transcode failed, sending original:", err);
      return null;
    }
  }

  // @return {Promise<{audio_base64: String, mime_type: String}|null>} — null
  // when the clip is too short to carry any speech.
  async function encode(blob) {
    if (!blob || blob.size < MIN_AUDIO_BYTES) return null;
    const wav = await toWav16k(blob);
    const payload = wav || blob;
    const bytes = new Uint8Array(await payload.arrayBuffer());
    let binary = "";
    for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
    return { audio_base64: btoa(binary), mime_type: payload.type || blob.type || "audio/webm" };
  }

  // opts.onSegment(blob) fires for every utterance, including the tail segment
  // produced by stop(). opts.onLevel(rms) drives input meters.
  // Rejects with err.code = "insecure_context" / "unsupported" before touching
  // the microphone, so callers can explain what the browser refused.
  // @return {Promise<{stop: Function, level: Function}>}
  async function start(opts) {
    const options = opts || {};
    if (!supported()) {
      const err = new Error("microphone unavailable");
      err.code = secure() ? "unsupported" : "insecure_context";
      throw err;
    }

    const stream = await navigator.mediaDevices.getUserMedia({
      audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: 1 },
    });
    const AudioCtx = window.AudioContext || window.webkitAudioContext;
    const audioCtx = new AudioCtx();
    // A context that came up suspended still feeds MediaRecorder but leaves the
    // analyser reading pure silence, which would look like "the user never spoke".
    if (audioCtx.state === "suspended") {
      audioCtx.resume().catch((e) => console.warn("[audio-recorder] resume failed:", e));
    }
    const source = audioCtx.createMediaStreamSource(stream);
    const analyser = audioCtx.createAnalyser();
    analyser.fftSize = 1024;
    source.connect(analyser);
    const buf = new Float32Array(analyser.fftSize);
    const mime = getSupportedMime();

    let active = true;
    let recorder = null;
    let chunks = [];
    let hadSpeech = false;
    let speechTicks = 0;
    let noiseFloor = 0.002;
    let segmentStart = 0;
    let silenceStart = 0;

    function rms() {
      analyser.getFloatTimeDomainData(buf);
      let sum = 0;
      for (let i = 0; i < buf.length; i++) sum += buf[i] * buf[i];
      return Math.sqrt(sum / buf.length);
    }

    function newRecorder() {
      const r = new MediaRecorder(stream, mime ? { mimeType: mime } : {});
      chunks = [];
      hadSpeech = false;
      speechTicks = 0;
      segmentStart = performance.now();
      silenceStart = 0;
      r.ondataavailable = (e) => { if (e.data && e.data.size > 0) chunks.push(e.data); };
      r.onstop = () => {
        const captured = chunks;
        const spoke = speechTicks >= VAD_MIN_SPEECH_TICKS;
        const started = segmentStart;
        if (active) newRecorder();
        if (spoke && performance.now() - started >= VAD_MIN_SPEECH_MS && captured.length && options.onSegment) {
          options.onSegment(new Blob(captured, mime ? { type: mime } : {}));
        }
      };
      r.start(200);
      recorder = r;
    }

    function tick() {
      if (!active) return;
      const now = performance.now();
      const level = rms();
      if (options.onLevel) options.onLevel(level);
      // Fast down, slow up: a quiet gap drops the floor immediately while
      // speech lifts it only slightly, so it settles on the background level
      // instead of chasing the speaker.
      noiseFloor += (level - noiseFloor) * (level < noiseFloor ? 0.25 : 0.002);
      const threshold = Math.max(VAD_MIN_RMS, noiseFloor * VAD_NOISE_FACTOR);

      if (level >= threshold) {
        speechTicks++;
        hadSpeech = true;
        silenceStart = 0;
      } else if (hadSpeech) {
        if (silenceStart === 0) silenceStart = now;
        else if (now - silenceStart >= VAD_SILENCE_HOLD_MS && recorder.state === "recording") recorder.stop();
      }

      if (now - segmentStart >= VAD_MAX_SEGMENT_MS && recorder.state === "recording") recorder.stop();
    }

    newRecorder();
    // setInterval, not requestAnimationFrame: rAF stops firing while the tab is
    // hidden or covered, which would leave one endless segment running.
    const timer = setInterval(tick, VAD_TICK_MS);

    function stop() {
      if (!active) return;
      active = false;
      clearInterval(timer);
      if (recorder && recorder.state === "recording") recorder.stop();
      stream.getTracks().forEach((track) => track.stop());
      try { audioCtx.close(); } catch (_e) { /* already closed */ }
    }

    return { stop: stop, level: rms };
  }

  window.Clacky = window.Clacky || {};
  window.Clacky.AudioRecorder = {
    secure: secure,
    supported: supported,
    getSupportedMime: getSupportedMime,
    encode: encode,
    start: start,
  };
})();
