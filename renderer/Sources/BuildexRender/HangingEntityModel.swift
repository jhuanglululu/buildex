import Foundation
import simd

enum HangingEntityModel {
  static func quads(_ entity: RenderEntity, data: SNBTValue, assets: VanillaAssets) throws
    -> [BakedBlockQuad]
  {
    var result: [BakedBlockQuad] = []
    if entity.type == "minecraft:painting" {
      let variant = data["variant"]?.text ?? "minecraft:kebab"
      let id = try BlockResource(variant)
      let file = assets.root.appendingPathComponent(
        "data/\(id.namespace)/painting_variant/\(id.path).json")
      let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
      let width = Float(json?["width"] as? Int ?? 1)
      let height = Float(json?["height"] as? Int ?? 1)
      guard width > 0, width <= 16, height > 0, height <= 16 else { throw ModelError.tooComplex }
      let asset = try BlockResource(json?["asset_id"] as? String ?? variant)
      let texture = "\(asset.namespace):painting/\(asset.path)"
      _ = try assets.texture(texture)
      for face in BlockFace.allCases {
        result.append(
          BakedBlockQuad(
            vertices: face.corners(
              [-width / 2, -height / 2, -0.03125],
              [width / 2, height / 2, 0.03125]), uv: [[0, 0], [0, 1], [1, 1], [1, 0]],
            texture: face == .south ? texture : "minecraft:painting/back", cull: nil,
            shade: 1, tinted: false, translucent: false))
      }
    } else {
      let glow = entity.type == "minecraft:glow_item_frame"
      let invisible = entity.frame?.invisible ?? (data["Invisible"]?.flag == true)
      let map = entity.frame?.appearance?.mapContents
      if !invisible {
        result += try BlockModelBaker(assets: assets).bake(
          BlockVariant(
            model: (glow ? "minecraft:block/glow_item_frame" : "minecraft:block/item_frame")
              + (map == nil ? "" : "_map"))
        )
        .transformed { $0 - SIMD3(repeating: 0.5) }
      }
      let item = entity.frame?.item ?? data["Item"]?["id"]?.text ?? data["item"]?["id"]?.text
      if let item {
        let sherds =
          entity.frame?.appearance?.sherds
          ?? data["Item"]?["components"]?["minecraft:pot_decorations"].map(
            SpecialBlockModels.potSides)
        let itemSNBT = try sherds.map(SpecialBlockModels.potData)
        let rotation =
          entity.frame.map { Float($0.rotation % 8) }
          ?? data["ItemRotation"]?.number ?? data["item_rotation"]?.number ?? 0
        let angle = rotation * .pi / 4
        if let map {
          result += try MapItemGeometry.quads(map, assets: assets, frameOnly: true).transformed {
            EntityModels.rotation([0, 0, Float(Int(rotation) % 4) * .pi / 2 + .pi])
              .act(($0 + SIMD3(-64, -64, -1)) / 128)
              + SIMD3(0, 0, invisible ? 0.5 : 0.4375)
          }
        } else {
          result += try ItemEntityModel.item(
            item, assets: assets, context: "fixed", skin: assets.skins[entity.id], snbt: itemSNBT,
            appearance: entity.frame?.appearance
          ).transformed {
            EntityModels.rotation([0, 0, angle]).act($0 * 0.5)
              + SIMD3(0, 0, invisible ? 0.5 : 0.4375)
          }
        }
      }
      if glow { for i in result.indices { result[i].emissive = true } }
      // Vanilla places the frame relative to its attachment direction. Local +Z faces
      // the support block; the fixed item transform is applied before this rotation.
      let facing = entity.frame?.facing
      let angles: SIMD3<Float>
      switch facing {
      case "UP": angles = [-.pi / 2, .pi, 0]
      case "DOWN": angles = [.pi / 2, .pi, 0]
      case "NORTH": angles = [0, 0, 0]
      case "SOUTH": angles = [0, .pi, 0]
      case "EAST": angles = [0, -.pi / 2, 0]
      case "WEST": angles = [0, .pi / 2, 0]
      default:
        angles = [entity.pitch * .pi / 180, (.pi - entity.yaw * .pi / 180), 0]
      }
      let turn =
        simd_quatf(angle: angles.x, axis: [1, 0, 0])
        * simd_quatf(angle: angles.y, axis: [0, 1, 0])
      return result.transformed { turn.act($0 - SIMD3(0, 0, 0.46875)) + entity.position }
    }
    let turn = EntityModels.rotation([-entity.pitch * .pi / 180, -entity.yaw * .pi / 180, 0])
    return result.transformed { turn.act($0) + entity.position }
  }
}
