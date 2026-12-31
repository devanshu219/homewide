// Runs on the audio thread: collects stereo sound as 16-bit samples and hands it over in 20 ms pieces.
class HomewideCapture extends AudioWorkletProcessor {
  constructor() {
    super();
    this.piece = new Int16Array(Math.round(sampleRate / 50) * 2);
    this.filled = 0;
  }
  process([input]) {
    const left = input[0], right = input[1] || left;
    for (let i = 0; i < 128; i++) {
      for (const channel of [left, right]) {
        const value = channel ? Math.max(-1, Math.min(1, channel[i])) : 0;
        this.piece[this.filled++] = Math.round(value * 32767);
      }
      if (this.filled === this.piece.length) {
        this.port.postMessage(this.piece.slice());
        this.filled = 0;
      }
    }
    return true;
  }
}
registerProcessor('homewide-capture', HomewideCapture);
