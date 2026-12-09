// The page's noise: the same C generator the plugin's engine runs
// (core/src/noiiise.c), compiled to WebAssembly and driven one render quantum
// at a time. Fades, the volume taper and mono all happen inside the generator,
// exactly as on the desktop and the phone.

class NoiiiseProcessor extends AudioWorkletProcessor {
  constructor(options) {
    super()
    this.exports = null
    this.state = Object.assign({ brightness: 0.1, volume: 0.6, playing: false, mono: false },
                               options.processorOptions.state)
    this.wasSilent = true
    this.port.onmessage = (event) => {
      Object.assign(this.state, event.data)
      this.apply()
    }
    const { bytes, seed } = options.processorOptions
    WebAssembly.instantiate(bytes, {}).then(({ instance }) => {
      const x = instance.exports
      if (x._initialize) x._initialize()
      x.nz_web_init(sampleRate, seed, this.state.brightness)
      this.exports = x
      this.apply()
      this.port.postMessage({ ready: true })
    }, (error) => this.port.postMessage({ error: String(error) }))
  }

  apply() {
    if (!this.exports) return
    const s = this.state
    this.exports.nz_web_set(s.brightness, s.volume, s.playing ? 1 : 0, s.mono ? 1 : 0)
  }

  process(inputs, outputs) {
    const out = outputs[0]
    if (!this.exports || !out || out.length === 0) return true
    const frames = out[0].length
    const x = this.exports
    x.nz_web_render(frames)
    // Views are made per quantum: memory never grows, but a view made once
    // would go stale if it ever did.
    const memory = x.memory.buffer
    out[0].set(new Float32Array(memory, x.nz_web_left(), frames))
    if (out.length > 1) out[1].set(new Float32Array(memory, x.nz_web_right(), frames))
    // Tell the page once the fade out has finished, so it can let the audio
    // device sleep.
    const silent = x.nz_web_silent() !== 0
    if (silent !== this.wasSilent) {
      this.wasSilent = silent
      this.port.postMessage({ silent })
    }
    return true
  }
}

registerProcessor("noiiise", NoiiiseProcessor)
