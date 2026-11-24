import simd

struct ModelMotion: Hashable {
  var pivot: SIMD3<Float>
  var axis: SIMD3<Float>
  var amplitude: Float
  var period: Float
  var phase: Float = 0
  var bob: Float = 0
  var spin = false
  var bobPeriod: Float? = nil
  var hinge: HingeMotion? = nil
  var billboard = false
  var billboardAxes: String = "center"
  var keyframes: [Keyframe]? = nil
  var repeats = true

  struct Keyframe: Hashable {
    var time: Float
    var rotation: SIMD4<Float>
    var translation: SIMD3<Float> = .zero
  }

  func sample(at time: Float) -> (simd_quatf, SIMD3<Float>)? {
    guard let frames = keyframes, let first = frames.first, let last = frames.last else {
      return nil
    }
    if time <= first.time { return (simd_quatf(vector: first.rotation), first.translation) }
    if time >= last.time { return (simd_quatf(vector: last.rotation), last.translation) }
    guard let end = frames.firstIndex(where: { $0.time >= time }), end > 0 else { return nil }
    let a = frames[end - 1]
    let b = frames[end]
    let t = (time - a.time) / max(0.00001, b.time - a.time)
    return (
      simd_slerp(simd_quatf(vector: a.rotation), simd_quatf(vector: b.rotation), t),
      a.translation + (b.translation - a.translation) * t
    )
  }

  struct HingeMotion: Hashable {
    var pivot: SIMD3<Float>
    var axis: SIMD3<Float>
    var amplitude: Float
    var period: Float
    var phase: Float
  }

}
