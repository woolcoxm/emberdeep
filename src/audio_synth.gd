extends RefCounted

## Procedural sound synthesis for Emberdeep.
## "Actual sounds, not 8-bit noises" is the spec: every effect is built from
## shaped noise bursts, damped resonances and partial stacks with real
## envelopes and one-pole filtering — synthesized at load, no asset files,
## fully deterministic seeds so runs stay reproducible.

const RATE := 22050


static func build(name: String) -> AudioStreamWAV:
	match name:
		"impact":
			return _impact()
		"hurt":
			return _hurt()
		"glug":
			return _glug()
		"chime":
			return _chime()
		"chest":
			return _chest()
		"whoosh":
			return _whoosh()
		"stone":
			return _stone()
		"fanfare":
			return _fanfare()
		"roar":
			return _roar()
		"death":
			return _death()
		"step":
			return _step()
		"hiss":
			return _hiss()
	return _chime()


## Per-biome looping ambience: detuned drone + wind bed + sparse plucks,
## crossfaded at the seam so the loop is click-free.
static func ambience(biome: int) -> AudioStreamWAV:
	var base_freqs := [55.0, 49.0, 58.0, 44.0, 62.0, 51.0]
	var f := float(base_freqs[biome % base_freqs.size()])
	var dur := 6.0
	var n := int(RATE * dur)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1000 + biome * 77
	var out := PackedFloat32Array()
	out.resize(n)
	var wind_y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		# drone: two detuned partials with a slow amplitude LFO
		var lfo := 0.6 + 0.4 * sin(TAU * (1.0 / dur) * t * 2.0 + biome)
		var drone := (sin(TAU * f * t) + 0.5 * sin(TAU * f * 1.5 * t + 0.7)) * 0.16 * lfo
		# wind bed: low-passed noise, slowly swelling
		wind_y += 0.02 * (rng.randf_range(-1.0, 1.0) - wind_y)
		var wind := wind_y * (0.5 + 0.5 * sin(TAU * (1.0 / dur) * t + 2.1)) * 0.5
		out[i] = drone + wind
	# sparse plucks on a pentatonic of the base freq
	var scale := [4.0, 4.5, 6.0, 8.0, 9.0]
	for k in range(5):
		var start := float(rng.randi_range(0, int(dur * RATE) - RATE)) / RATE
		var freq := f * float(scale[k % scale.size()])
		var pluck_n := int(RATE * 1.4)
		var s0 := int(start * RATE)
		for i in range(pluck_n):
			if s0 + i >= n:
				break
			var t2 := float(i) / RATE
			var env := exp(-t2 * 3.0)
			out[s0 + i] += (sin(TAU * freq * t2) + 0.3 * sin(TAU * freq * 2.0 * t2)) * 0.10 * env
	# crossfade the last 0.4s into the first 0.4s for a clean loop
	var xf := int(RATE * 0.4)
	for i in range(xf):
		var w := float(i) / float(xf)
		var tail := n - xf + i
		out[tail] = out[tail] * (1.0 - w) + out[i] * w
	return _wav(out)


# ------------------------------------------------------------------- helpers

static func _wav(samples: PackedFloat32Array) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in range(samples.size()):
		data.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32000.0))
	var s := AudioStreamWAV.new()
	s.format = AudioStreamWAV.FORMAT_16_BITS
	s.mix_rate = RATE
	s.stereo = false
	s.data = data
	return s


static func _noise(rng: RandomNumberGenerator, n: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(n)
	for i in range(n):
		out[i] = rng.randf_range(-1.0, 1.0)
	return out


# --------------------------------------------------------------- sound bodies

static func _impact() -> AudioStreamWAV:
	# crunch (low-passed noise burst) over a damped low thump
	var n := int(RATE * 0.16)
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		y += 0.4 * (src[i] - y)
		var thump := sin(TAU * 85.0 * t * (1.0 - t * 1.2)) * exp(-t * 24.0)
		out[i] = y * exp(-t * 26.0) * 0.9 + thump * 0.8
	return _wav(out)


static func _hurt() -> AudioStreamWAV:
	# sharper than impact: band-limited crack + mid thud
	var n := int(RATE * 0.14)
	var rng := RandomNumberGenerator.new()
	rng.seed = 22
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	var z := 0.0
	for i in range(n):
		var t := float(i) / RATE
		y += 0.6 * (src[i] - y)          # lowpass
		z += 0.15 * (y - z)              # second stage -> tighter band
		var thud := sin(TAU * 140.0 * t) * exp(-t * 30.0)
		out[i] = (y - z) * exp(-t * 30.0) * 1.4 + thud * 0.7
	return _wav(out)


static func _glug() -> AudioStreamWAV:
	# two descending blips plus a small splash of noise
	var n := int(RATE * 0.35)
	var rng := RandomNumberGenerator.new()
	rng.seed = 33
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	for i in range(n):
		var t := float(i) / RATE
		var f := 300.0 if t < 0.12 else 180.0
		var ph := TAU * f * t + (TAU * 300.0 - TAU * 180.0) * 0.06 * minf(t, 0.12) / 0.06
		var blip := sin(ph) * exp(-fmod(t, 0.14) * 18.0) * 0.5
		var splash := src[i] * exp(-t * 12.0) * 0.25
		out[i] = blip + splash
	return _wav(out)


static func _chime() -> AudioStreamWAV:
	# inharmonic partial stack: metal-ish, not a beep
	var n := int(RATE * 0.5)
	var out := PackedFloat32Array()
	out.resize(n)
	var parts := [880.0, 1320.0, 1790.0, 2640.0]
	var amps := [1.0, 0.5, 0.3, 0.18]
	for i in range(n):
		var t := float(i) / RATE
		var v := 0.0
		for k in range(parts.size()):
			v += sin(TAU * parts[k] * t + k) * amps[k] * exp(-t * (6.0 + k * 3.0))
		out[i] = v * 0.35
	return _wav(out)


static func _chest() -> AudioStreamWAV:
	# wooden creak (slow pitch-scan partial) + latch click + chime tail
	var n := int(RATE * 0.6)
	var rng := RandomNumberGenerator.new()
	rng.seed = 44
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		y += 0.1 * (src[i] - y)
		var creak := sin(TAU * (120.0 + 60.0 * t) * t) * exp(-t * 6.0) * 0.3
		var click := src[i] * exp(-t * 60.0) * 0.5
		var tail := sin(TAU * 990.0 * t) * exp(-(t - 0.15) * 8.0) * 0.25 if t > 0.15 else 0.0
		out[i] = y * exp(-t * 8.0) * 0.6 + creak + click + tail
	return _wav(out)


static func _whoosh() -> AudioStreamWAV:
	# fire nova: noise through a sweeping lowpass with a swell envelope
	var n := int(RATE * 0.55)
	var rng := RandomNumberGenerator.new()
	rng.seed = 55
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		var prog := t / 0.55
		var coef := lerpf(0.5, 0.05, prog)   # cutoff sweeps down
		y += coef * (src[i] - y)
		var swell := sin(prog * PI)          # rise and fall
		var sub := sin(TAU * 60.0 * t) * exp(-t * 8.0) * 0.5
		out[i] = y * swell * 1.6 + sub
	return _wav(out)


static func _stone() -> AudioStreamWAV:
	# stairs: gravel crackle + slab thud
	var n := int(RATE * 0.3)
	var rng := RandomNumberGenerator.new()
	rng.seed = 66
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		y += 0.25 * (src[i] - y)
		var crackle := src[i] * exp(-t * 14.0) * 0.4
		var thud := sin(TAU * 70.0 * t) * exp(-t * 16.0) * 0.8
		out[i] = y * exp(-t * 10.0) + crackle * 0.5 + thud
	return _wav(out)


static func _fanfare() -> AudioStreamWAV:
	# level-up: warm pad chord (root/fifth/octave) swelling, not a jingle
	var n := int(RATE * 1.1)
	var out := PackedFloat32Array()
	out.resize(n)
	var parts := [220.0, 330.0, 440.0, 550.0]
	for i in range(n):
		var t := float(i) / RATE
		var swell := minf(t / 0.15, 1.0) * exp(-maxf(t - 0.3, 0.0) * 2.2)
		var v := 0.0
		for k in range(parts.size()):
			v += sin(TAU * parts[k] * t + k * 0.4) * (1.0 / (k + 1.0))
		out[i] = v * 0.3 * swell
	return _wav(out)


static func _roar() -> AudioStreamWAV:
	# boss: harmonic stack with pitch drop and growl modulation
	var n := int(RATE * 0.8)
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		var prog := t / 0.8
		var f := lerpf(95.0, 48.0, prog)
		var growl := 1.0 + 0.4 * sin(TAU * 23.0 * t)   # amplitude modulation
		var harm := sin(TAU * f * t) + 0.5 * sin(TAU * f * 2.0 * t) + 0.25 * sin(TAU * f * 3.0 * t)
		y += 0.3 * (src[i] - y)
		out[i] = (harm * 0.4 + y * 0.5) * growl * sin(prog * PI) * 0.9
	return _wav(out)


static func _death() -> AudioStreamWAV:
	# descending rumble with a final soft impact
	var n := int(RATE * 1.0)
	var rng := RandomNumberGenerator.new()
	rng.seed = 88
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		var prog := t / 1.0
		var f := lerpf(120.0, 35.0, prog * prog)
		y += 0.15 * (src[i] - y)
		out[i] = sin(TAU * f * t) * 0.5 * (1.0 - prog) + y * 0.6 * (1.0 - prog)
	return _wav(out)


static func _step() -> AudioStreamWAV:
	var n := int(RATE * 0.06)
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		y += 0.3 * (src[i] - y)
		out[i] = y * exp(-t * 50.0) * 0.35
	return _wav(out)


static func _hiss() -> AudioStreamWAV:
	# vent: high-passed noise swell
	var n := int(RATE * 0.45)
	var rng := RandomNumberGenerator.new()
	rng.seed = 111
	var src := _noise(rng, n)
	var out := PackedFloat32Array()
	out.resize(n)
	var y := 0.0
	for i in range(n):
		var t := float(i) / RATE
		y += 0.7 * (src[i] - y)
		var hp := src[i] - y
		out[i] = hp * sin((t / 0.45) * PI) * 0.5
	return _wav(out)