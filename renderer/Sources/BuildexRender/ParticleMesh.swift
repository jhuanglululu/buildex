import Foundation
import simd

/// Detail meshes of particles: each one a square facing the camera, turned by its roll, its own
/// part so it turns about its own centre.
enum ParticleMesh {
  /// The meshes of `particles`, positioned from the record's first section's first cell.
  /// Textures that cannot be read leave their particles out and are named in `unsupported`.
  static func effects(
    _ particles: BlockParticles, record: SnapshotRecord, assets: AssetCache
  ) -> SnapshotEffects {
    var builder = DetailBuilder()
    var unsupported = particles.unsupported
    var ids: [String: UInt16?] = [:]
    let origin = SIMD3<Double>(
      Double(record.origin.x) * 16, Double(record.origin.y) * 16, Double(record.origin.z) * 16)
    let corners: [(SIMD2<Float>, SIMD2<Float>)] = [
      (SIMD2(-1, -1), SIMD2(0, 1)), (SIMD2(1, -1), SIMD2(1, 1)), (SIMD2(1, 1), SIMD2(1, 0)),
      (SIMD2(-1, 1), SIMD2(0, 0)),
    ]
    for (number, particle) in particles.instances.enumerated() {
      let texture: UInt16
      if let known = ids[particle.texture] {
        guard let known else { continue }
        texture = known
      } else {
        let found = try? assets.textureID(particle.texture)
        ids[particle.texture] = found
        guard let found else {
          unsupported.insert("Particles of the missing texture \(particle.texture) are not drawn")
          continue
        }
        texture = found
      }
      let center = SIMD3<Float>(particle.position - origin)
      let motion = ModelMotion(
        pivot: center, axis: [0, 1, 0], amplitude: 0, period: 1, billboard: true,
        billboardAxes: "center")
      guard
        let part = try? builder.part(
          DetailBuilder.PartKey(owner: "particle \(number)", motion: motion, uvScroll: nil))
      else {
        unsupported.insert("Particles past \(DetailBuilder.totalPartLimit) are not drawn")
        break
      }
      let clamped = simd_clamp(
        particle.color, SIMD4<Float>(repeating: 0), SIMD4<Float>(repeating: 1))
      let color = (clamped * Float(255)).rounded(.toNearestOrAwayFromZero)
      let turn = SIMD2(cos(particle.roll), sin(particle.roll))
      for (corner, uv) in corners {
        let turned = SIMD2(
          corner.x * turn.x - corner.y * turn.y, corner.x * turn.y + corner.y * turn.x)
        let at = center + SIMD3(turned * particle.size, 0)
        let vertex = DetailVertex(
          x: at.x, y: at.y, z: at.z, u: uv.x, v: uv.y, texture: texture, sky: particle.light.x,
          block: particle.light.y, r: UInt8(color.x), g: UInt8(color.y), b: UInt8(color.z),
          a: UInt8(color.w), part: part, flags: 0)
        if particle.translucent {
          builder.translucent.append(vertex)
        } else {
          builder.opaque.append(vertex)
        }
      }
    }
    return SnapshotEffects(
      meshes: builder.finish(), unsupported: unsupported, madeTextures: assets.lease())
  }
}
