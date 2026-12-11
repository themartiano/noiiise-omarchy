// The field on the page: the plugin's two passes (shaders/field.glsl) on
// WebGL 2. Broad clouds at half resolution into a texture, then grain at the
// display's full resolution. Pointer handling and the clocks follow Field.qml,
// so the page's sand moves, gathers and answers like the bar's.

const P = window.NoiiisePlayback

const VERTEX = `#version 300 es
uniform float flipY;
out vec2 vUv;
void main() {
  vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
  vUv = vec2(p.x, mix(p.y, 1.0 - p.y, flipY));
  gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}`

function compile(gl, type, source) {
  const shader = gl.createShader(type)
  gl.shaderSource(shader, source)
  gl.compileShader(shader)
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader))
  return shader
}

function program(gl, fragment) {
  const p = gl.createProgram()
  gl.attachShader(p, compile(gl, gl.VERTEX_SHADER, VERTEX))
  gl.attachShader(p, compile(gl, gl.FRAGMENT_SHADER, fragment))
  gl.linkProgram(p)
  if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p))
  const uniforms = {}
  const count = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS)
  for (let i = 0; i < count; i++) {
    const info = gl.getActiveUniform(p, i)
    uniforms[info.name] = gl.getUniformLocation(p, info.name)
  }
  return { program: p, uniforms }
}

export class Field {
  // `host` gives the field its state and hears what the pointer does:
  // { state, toggle(), adjustVolume(d), adjustBrightness(d), touched() }.
  constructor(canvas, sources, host) {
    this.canvas = canvas
    this.host = host
    const gl = canvas.getContext("webgl2", { antialias: false, premultipliedAlpha: true, alpha: true })
    if (!gl) throw new Error("WebGL 2 is not available")
    this.gl = gl
    this.clouds = program(gl, sources.clouds)
    this.grain = program(gl, sources.grain)
    this.vao = gl.createVertexArray()
    this.texture = gl.createTexture()
    this.framebuffer = gl.createFramebuffer()
    this.textureSize = [0, 0]

    this.radius = 2
    this.grainScale = 1.25
    this.seed = Math.floor(Math.random() * 997) + 3.17
    this.reduceMotion = matchMedia("(prefers-reduced-motion: reduce)")
    this.reduceMotion.addEventListener("change", () => this.update())

    this.clock = P.create()
    this.gather = 0
    this.gatherTarget = 0
    this.touchPoint = [-1000, -1000]
    this.wave = [0, 0, 0, 0]
    this.pulse = 0
    this.pulseCenter = [0.5, 0.5]
    this.wasPlaying = host.state.playing
    this.playedOnce = host.state.playing
    this.lastFrame = 0
    this.frameRequested = false
    P.suspend(this.clock, host.state.playing)

    this.resize = this.resize.bind(this)
    new ResizeObserver(this.resize).observe(canvas)
    this.attachPointer()
    this.resize()
  }

  get animates() { return !this.reduceMotion.matches }

  // The service changed something: draw it, and keep drawing while it moves.
  update() {
    const playing = this.host.state.playing
    if (playing) this.playedOnce = true
    if (playing !== this.wasPlaying) {
      this.wasPlaying = playing
      if (this.animates) {
        this.pulseCenter = this.host.state.lastTouch.slice()
        this.pulse = playing ? 1 : -0.5
      }
    }
    this.request()
  }

  // Paused, the sand drifts on slowly, a little livelier until noise first
  // plays on this page, as in the app.
  pausedPace() {
    if (!this.animates) return 0
    return this.playedOnce ? P.PAUSED_PACE : P.OPENING_PACE
  }

  // Playing, coming alive or dying down, or answering the pointer: every
  // display frame. The slow paused drift alone: 30 a second.
  smooth() {
    return this.host.state.playing || P.isWaking(this.clock) || this.gather > 0.001 || this.gatherTarget > 0
      || this.wave[3] > 0 || Math.abs(this.pulse) > 0.001
  }

  needsFrames() {
    if (this.host.visible && !this.host.visible()) return false
    // Without motion the field changes only when something does; update()
    // draws that.
    if (!this.animates) return false
    return this.smooth() || P.isSettling(this.clock) || this.pausedPace() > 0
  }

  request() {
    if (this.frameRequested || (this.host.visible && !this.host.visible())) return
    this.frameRequested = true
    requestAnimationFrame((now) => this.frame(now))
  }

  frame(now) {
    this.frameRequested = false
    // Closed or hidden since this frame was asked for: nothing to draw.
    if ((this.host.visible && !this.host.visible()) || document.hidden) {
      this.lastFrame = 0
      return
    }
    // The slow paused drift alone advances about 31 times a second, as in the
    // plugin. A field that has stilled meanwhile draws once more, below.
    if (this.lastFrame && now - this.lastFrame < 1000 / 31 && !this.smooth() && this.needsFrames()) {
      this.request()
      return
    }
    const delta = this.lastFrame ? (now - this.lastFrame) / 1000 : 0
    this.lastFrame = now
    this.advance(delta)
    this.draw()
    if (this.needsFrames() && !document.hidden) this.request()
    else this.lastFrame = 0
  }

  advance(delta) {
    const s = this.host.state
    P.advance(this.clock, delta, s.playing, this.animates, s.brightness, s.volume, this.pausedPace())
    const dt = Math.min(Math.max(delta, 0), 0.1)
    if (!this.animates) {
      this.gather = 0
      this.wave = [0, 0, 0, 0]
      this.pulse = 0
      return
    }
    this.gather += (this.gatherTarget - this.gather)
      * (1 - Math.exp(-dt / (this.gatherTarget > this.gather ? 0.55 : 0.12)))
    if (this.gather < 0.001 && this.gatherTarget === 0) this.gather = 0
    if (this.wave[3] > 0) {
      const age = this.wave[2] + dt
      this.wave = age > 2.6 ? [0, 0, 0, 0] : [this.wave[0], this.wave[1], age, this.wave[3]]
    }
    if (this.pulse !== 0) {
      this.pulse *= Math.exp(-dt / 0.32)
      if (Math.abs(this.pulse) < 0.001) this.pulse = 0
    }
  }

  get dpr() { return Math.min(2, window.devicePixelRatio || 1) }

  resize() {
    const rect = this.canvas.getBoundingClientRect()
    this.width = Math.max(1, rect.width)
    this.height = Math.max(1, rect.height)
    const dpr = this.dpr
    this.canvas.width = Math.max(1, Math.round(this.width * dpr))
    this.canvas.height = Math.max(1, Math.round(this.height * dpr))
    const gl = this.gl
    const tw = Math.max(1, Math.ceil(this.canvas.width / 2))
    const th = Math.max(1, Math.ceil(this.canvas.height / 2))
    if (tw !== this.textureSize[0] || th !== this.textureSize[1]) {
      this.textureSize = [tw, th]
      gl.bindTexture(gl.TEXTURE_2D, this.texture)
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, tw, th, 0, gl.RGBA, gl.UNSIGNED_BYTE, null)
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.framebuffer)
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, this.texture, 0)
      gl.bindFramebuffer(gl.FRAMEBUFFER, null)
    }
    this.request()
  }

  draw() {
    const gl = this.gl
    const s = this.host.state
    const life = P.life(this.clock)
    const dpr = this.dpr
    gl.bindVertexArray(this.vao)
    gl.disable(gl.BLEND)

    // Clouds: they read the field in logical pixels, as in the plugin.
    let u = this.clouds.uniforms
    gl.useProgram(this.clouds.program)
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.framebuffer)
    gl.viewport(0, 0, this.textureSize[0], this.textureSize[1])
    gl.uniform1f(u.flipY, 0)
    gl.uniform2f(u.resolution, this.width, this.height)
    gl.uniform1f(u.brightness, s.brightness)
    gl.uniform1f(u.loudness, s.volume)
    gl.uniform1f(u.life, life)
    const at = P.cloudOffsets(this.clock.time, this.seed)
    gl.uniform4fv(u.warpA01, at.warpA.slice(0, 4))
    gl.uniform4fv(u.warpA23, at.warpA.slice(4))
    gl.uniform4fv(u.warpB01, at.warpB.slice(0, 4))
    gl.uniform4fv(u.warpB23, at.warpB.slice(4))
    gl.uniform4fv(u.flow01, at.flow.slice(0, 4))
    gl.uniform4fv(u.flow23, at.flow.slice(4))
    gl.uniform2fv(u.mist, at.mist)
    gl.uniform4f(u.touch, this.touchPoint[0], this.touchPoint[1], this.gather, 0)
    gl.uniform4fv(u.wave, this.wave)
    gl.drawArrays(gl.TRIANGLES, 0, 3)

    // Grain, at the display's own resolution.
    u = this.grain.uniforms
    gl.useProgram(this.grain.program)
    gl.bindFramebuffer(gl.FRAMEBUFFER, null)
    gl.viewport(0, 0, this.canvas.width, this.canvas.height)
    gl.clearColor(0, 0, 0, 0)
    gl.clear(gl.COLOR_BUFFER_BIT)
    gl.activeTexture(gl.TEXTURE0)
    gl.bindTexture(gl.TEXTURE_2D, this.texture)
    gl.uniform1i(u.clouds, 0)
    gl.uniform1f(u.flipY, 1)
    gl.uniform2f(u.resolution, this.canvas.width, this.canvas.height)
    gl.uniform1f(u.loudness, s.volume)
    gl.uniform1f(u.life, life)
    gl.uniform1f(u.grainPhase, P.shaderGrainPhase(this.clock))
    gl.uniform1f(u.grainSize, Math.max(1.6, this.grainScale * dpr))
    gl.uniform1f(u.seed, this.seed)
    gl.uniform1f(u.radius, this.radius * dpr)
    gl.uniform4f(u.pulse, this.pulseCenter[0] * this.canvas.width, this.pulseCenter[1] * this.canvas.height,
                 this.pulse, 0)
    gl.drawArrays(gl.TRIANGLES, 0, 3)
  }

  // --- input, as Field.qml ------------------------------------------------

  attachPointer() {
    const el = this.canvas
    let press = null
    const local = (e) => {
      const r = el.getBoundingClientRect()
      return [e.clientX - r.left, e.clientY - r.top]
    }
    const remember = (x, y) => {
      this.host.state.lastTouch = [x / Math.max(1, this.width), y / Math.max(1, this.height)]
    }

    el.addEventListener("pointerdown", (e) => {
      if (e.button !== 0) return
      el.setPointerCapture(e.pointerId)
      const [x, y] = local(e)
      press = { x, y, lastX: x, lastY: y, time: performance.now(), dragging: false, axis: "", along: 0, across: 0 }
      this.touchPoint = [x, y]
      this.gatherTarget = 1
      el.classList.add("pressed")
      this.host.touched()
      this.request()
    })

    el.addEventListener("pointermove", (e) => {
      if (!press) return
      const [x, y] = local(e)
      let dx = x - press.lastX, dy = y - press.lastY
      const now = performance.now()
      const elapsed = Math.max(1, now - press.time)
      press.lastX = x
      press.lastY = y
      press.time = now
      this.touchPoint = [x, y]
      if (!press.dragging) {
        const tx = x - press.x, ty = y - press.y
        if (Math.hypot(tx, ty) < 6) return
        press.dragging = true
        press.axis = Math.abs(tx) > Math.abs(ty) ? "x" : "y"
        this.gatherTarget = 0
        el.classList.add("dragging")
        dx = tx
        dy = ty
      }
      // Turning: the other direction has clearly taken over lately.
      const along = press.axis === "x" ? Math.abs(dx) : Math.abs(dy)
      const across = press.axis === "x" ? Math.abs(dy) : Math.abs(dx)
      press.along = press.along * 0.85 + along
      press.across = press.across * 0.85 + across
      if (press.across > 24 && press.across > press.along * 2.2) {
        press.axis = press.axis === "x" ? "y" : "x"
        press.along = press.across
        press.across = 0
      }
      // Slow movements fine-tune; fast strokes cover more ground.
      const speed = Math.hypot(dx, dy) / elapsed
      const gain = 1 + Math.min(2, Math.max(0, (speed - 0.35) * 1.4))
      if (press.axis === "y") this.host.adjustVolume(-dy / 280 * gain)
      else this.host.adjustBrightness(dx / 560 * gain)
    })

    const release = (e, cancelled) => {
      if (!press) return
      const [x, y] = local(e)
      this.gatherTarget = 0
      el.classList.remove("pressed", "dragging")
      if (!cancelled) {
        remember(x, y)
        if (!press.dragging) {
          if (this.animates) this.wave = [x, y, 0, 0.45 + 0.55 * this.gather]
          this.host.toggle()
        } else if (this.animates) {
          this.wave = [x, y, 0, 0.16]
        }
      }
      press = null
      this.request()
    }
    el.addEventListener("pointerup", (e) => release(e, false))
    el.addEventListener("pointercancel", (e) => release(e, true))

    el.addEventListener("wheel", (e) => {
      // A page scrolls under the pointer: the field takes the wheel only
      // once it is in use.
      if (this.host.wantsWheel && !this.host.wantsWheel()) return
      let dy = -e.deltaY, dx = -e.deltaX
      if (e.deltaMode === 1) { dy *= 20; dx *= 20 }
      if (e.shiftKey) { dx = dx !== 0 ? dx : dy; dy = 0 }
      if (Math.abs(dy) >= Math.abs(dx)) this.host.adjustVolume(dy / 400)
      else this.host.adjustBrightness(-dx / 800)
      const [x, y] = local(e)
      remember(x, y)
      this.host.touched()
      e.preventDefault()
    }, { passive: false })
  }
}
