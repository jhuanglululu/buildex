import Foundation
import simd

struct RenderEntity: Codable {
  var id: String
  var type: String
  var x: Double, y: Double, z: Double
  var yaw: Float, pitch: Float, bodyYaw: Float
  var pose: String
  var snbt: String
  var textures: [String]
  var equipment: [String: String]
  var displayBlock: String? = nil
  var displayOffset: Int? = nil
  var frame: FrameAppearance? = nil
  var riding: Bool? = nil
  var bedFacing: String? = nil
  var mainArm: String? = nil
  var equipmentAppearance: [String: ItemAppearance]? = nil
  var displayItem: String? = nil
  var displayAppearance: ItemAppearance? = nil
  var playerAppearance: PlayerAppearance? = nil
  var animation: Animation? = nil
  /// The name a player's or mannequin's label shows; absent in older captures.
  var name: String? = nil
  /// Mob fields: the ids of the entity it rides and of its riders, and the state that changes
  /// a mob's look.
  var vehicle: String? = nil
  var passengers: [String]? = nil
  var baby: Bool? = nil
  var tame: Bool? = nil
  var angry: Bool? = nil
  var cold: Bool? = nil
  var invisible: Bool? = nil

  struct PlayerAppearance: Codable {
    var skinLayers: Int? = nil
    var capeTexture: String? = nil
  }
  struct Animation: Codable {
    var age: Float? = nil
    var attackTime: Float? = nil
    var attackArm: String? = nil
    var swinging: Bool? = nil
    var swingTime: Int? = nil
    var swingDuration: Int? = nil
    var swingAnimationType: String? = nil
    var usingItem: Bool? = nil
    var useTicks: Float? = nil
    var useDuration: Float? = nil
    var useAnimation: String? = nil
    var useHand: String? = nil
    var walkPosition: Float? = nil
    var walkSpeed: Float? = nil
    var swimAmount: Float? = nil
    var fallFlyingTicks: Float? = nil
    var crouching: Bool? = nil
    var swimming: Bool? = nil
    var fallFlying: Bool? = nil
    var velocity: [Float]? = nil
    var crossbowChargeDuration: Float? = nil
  }

  struct FrameAppearance: Codable {
    var item: String
    var invisible: Bool
    var rotation: Int
    var facing: String
    var appearance: ItemAppearance? = nil
  }
  struct ItemAppearance: Codable {
    var textures: [String]
    var profile: String?
    var sherds: [String]
    var itemModel: String? = nil
    var modelRemoved: Bool? = nil
    var glint: Bool? = nil
    var dyedColor: Int? = nil
    var potionColor: Int? = nil
    var mapContents: MapItemGeometry.Contents? = nil
    var fireworkColor: Int? = nil
    var trimMaterial: String? = nil
    var trimPattern: String? = nil
    var customModelData: CustomModelData? = nil
    var damage: Int? = nil
    var maxDamage: Int? = nil
    var count: Int? = nil
    var broken: Bool? = nil
    var chargeType: String? = nil
    var bannerPatterns: [BannerPattern]? = nil
    var baseColor: String? = nil
    var blockState: String? = nil
    var componentTypes: [String]? = nil
    var kineticForwardMovement: Float? = nil
  }
  struct CustomModelData: Codable {
    var floats: [Float]
    var flags: [Bool]
    var strings: [String]
    var colors: [Int]
  }
  struct BannerPattern: Codable {
    var pattern: String
    var color: String
  }
  var position: SIMD3<Float> { [Float(x), Float(y), Float(z)] }

  func validate() throws {
    // Keys of skins and parts: never empty, never long.
    guard !id.isEmpty, id.utf8.count <= 256, !type.isEmpty, type.utf8.count <= 256 else {
      throw SnapshotFailure.invalidData
    }
    if let animation {
      let values = [
        animation.age, animation.attackTime, animation.useTicks,
        animation.useDuration, animation.walkPosition, animation.walkSpeed,
        animation.swimAmount, animation.fallFlyingTicks, animation.crossbowChargeDuration,
      ].compactMap { $0 }
      guard values.allSatisfy({ $0.isFinite && abs($0) <= 100_000_000 }),
        animation.attackTime.map({ (0...1).contains($0) }) != false,
        animation.swingDuration.map({ (1...1_000_000).contains($0) }) != false,
        animation.swingTime.map({ (-1...1_000_000).contains($0) }) != false,
        animation.velocity == nil || animation.velocity?.count == 3,
        animation.velocity?.allSatisfy({ $0.isFinite && abs($0) <= 1000 }) != false
      else { throw SnapshotFailure.invalidData }
    }
    guard (playerAppearance?.capeTexture?.utf8.count ?? 0) <= 4096 else {
      throw SnapshotFailure.invalidData
    }
    guard (equipmentAppearance?.count ?? 0) <= 8 else { throw SnapshotFailure.invalidData }
    let appearances =
      [frame?.appearance, displayAppearance].compactMap { $0 }
      + Array((equipmentAppearance ?? [:]).values)
    for appearance in appearances {
      guard appearance.kineticForwardMovement.map({ $0.isFinite && abs($0) <= 1000 }) != false
      else {
        throw SnapshotFailure.invalidData
      }
      if let map = appearance.mapContents {
        guard map.colors.utf8.count <= 22_000,
          Data(base64Encoded: map.colors)?.count == 16_384,
          map.decorations.count <= 256,
          map.decorations.allSatisfy({
            $0.type.utf8.count <= 1024 && ($0.name?.utf8.count ?? 0) <= 16_384
              && (-128...127).contains($0.x) && (-128...127).contains($0.y)
              && (0...15).contains($0.rotation)
          })
        else { throw SnapshotFailure.invalidData }
      }
      guard appearance.textures.count <= 4,
        appearance.textures.allSatisfy({ $0.utf8.count <= 16_384 }),
        appearance.sherds.count <= 4,
        appearance.sherds.allSatisfy({ $0.utf8.count <= 256 }),
        (appearance.bannerPatterns?.count ?? 0) <= 16,
        (appearance.componentTypes?.count ?? 0) <= 128,
        (appearance.customModelData?.floats.count ?? 0) <= 256,
        appearance.customModelData?.floats.allSatisfy(\.isFinite) != false,
        (appearance.customModelData?.flags.count ?? 0) <= 256,
        (appearance.customModelData?.strings.count ?? 0) <= 256,
        (appearance.customModelData?.colors.count ?? 0) <= 256,
        (try JSONEncoder().encode(appearance).count) <= 131_072
      else { throw SnapshotFailure.invalidData }
    }
    guard [x, y, z, Double(yaw), Double(pitch), Double(bodyYaw)].allSatisfy(\.isFinite),
      abs(x) <= 30_000_000, abs(z) <= 30_000_000, abs(y) <= 4096,
      snbt.utf8.count <= 262_144, textures.count <= 4,
      textures.allSatisfy({ $0.utf8.count <= 16_384 }), equipment.count <= 8,
      (vehicle?.utf8.count ?? 0) <= 256, (passengers?.count ?? 0) <= 256,
      passengers?.allSatisfy({ $0.utf8.count <= 256 }) != false
    else { throw SnapshotFailure.invalidData }
  }
}

extension SNBTValue {
  var number: Float? {
    guard let text else { return nil }
    guard let value = Float(text) ?? Float(text.dropLast()), value.isFinite else { return nil }
    return value
  }
  var flag: Bool { text == "true" || text == "1b" || text == "1" }
  var vector: SIMD3<Float>? {
    guard let items, items.count == 3 else { return nil }
    let values = items.compactMap(\.number)
    guard values.count == 3, values.allSatisfy(\.isFinite) else { return nil }
    return SIMD3(values[0], values[1], values[2])
  }
}
